package io.alkem.messenger.ui.shell

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.MEMO_HOLDER_PHONE_OVERLAY
import io.alkem.messenger.core.MobileRootTab
import io.alkem.messenger.core.SessionState
import io.alkem.messenger.core.TabletPrimarySection
import io.alkem.messenger.core.UnifiedDocumentTarget
import io.alkem.messenger.core.dispatchNotificationOpenTarget
import io.alkem.messenger.design.AlkemioAppMark
import io.alkem.messenger.design.AlkemioClarityTheme
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityCountBadge
import io.alkem.messenger.DocumentActivity
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.platform.NotificationCoordinator
import kotlinx.coroutines.launch
import io.alkem.messenger.ui.ClarityBreakpoint
import io.alkem.messenger.ui.LocalTextInputFocusCount
import io.alkem.messenger.ui.activity.ActivityDetailCanvas
import io.alkem.messenger.ui.activity.ActivityFeedScreen
import io.alkem.messenger.ui.auth.SignInScreen
import io.alkem.messenger.ui.call.CallStageScreen
import io.alkem.messenger.ui.call.IncomingCallBanner
import io.alkem.messenger.ui.call.MinimizedCallBubble
import io.alkem.messenger.ui.chats.ChatListPane
import io.alkem.messenger.ui.collab.CollaboraOfficeScreen
import io.alkem.messenger.ui.collab.MemoEditorScreen
import io.alkem.messenger.ui.collab.PdfDocumentScreen
import io.alkem.messenger.ui.collab.WhiteboardViewerScreen
import io.alkem.messenger.ui.inspector.InspectorPanel
import io.alkem.messenger.ui.media.MediaLightboxOverlay
import io.alkem.messenger.ui.settings.SettingsScreen
import io.alkem.messenger.ui.sheets.FolderEditorBottomSheet
import io.alkem.messenger.ui.sheets.NewChatBottomSheet
import io.alkem.messenger.ui.sheets.ProfileEditorBottomSheet
import io.alkem.messenger.ui.sheets.QuickSwitcherDialog
import io.alkem.messenger.ui.spaces.AlkemioSearchOverlay
import io.alkem.messenger.ui.spaces.DiscussionPanel
import io.alkem.messenger.ui.spaces.PhoneDiscussionBottomSheet
import io.alkem.messenger.ui.spaces.PlatformForumScreen
import io.alkem.messenger.ui.spaces.PostComposerSheet
import io.alkem.messenger.ui.spaces.PostDeleteConfirmDialog
import io.alkem.messenger.ui.spaces.SpaceApplicationSheet
import io.alkem.messenger.ui.spaces.SpaceLensWorkspace
import io.alkem.messenger.ui.spaces.SpacesSwitcherScreen
import io.alkem.messenger.ui.timeline.ForwardMessageBottomSheet
import io.alkem.messenger.ui.timeline.TimelinePane
import io.alkem.messenger.ui.timeline.openSafeBrowserUrl
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiCallSurfaceMode
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiRoomKind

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
    val context = LocalContext.current
    // ADR-0014 device-class rule: Tablets (max display smallest width >= 600dp) open Whiteboards with EDIT
    // intent (even in split-screen multi-window); Phones (< 600dp) are strictly VIEW-only.
    val isTabletDevice = ClarityBreakpoint.isTabletDeviceClass(context)
    // Hoisted chat-list LazyListState so pushing into a chat and returning preserves exact scroll position
    val chatListState = rememberLazyListState()

    // Request POST_NOTIFICATIONS runtime permission (API 33+) strictly ONCE after SignedIn
    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { _ ->
        store.markNotificationsPermissionPrompted()
    }
    LaunchedEffect(uiState.sessionState) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            store.shouldPromptNotificationsPermission() &&
            !NotificationCoordinator.hasNotificationPermission(context)
        ) {
            store.markNotificationsPermissionPrompted()
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    // Open same-origin external URLs routed from notification taps safely in Custom Tabs
    LaunchedEffect(uiState.pendingExternalBrowserUrl) {
        val url = uiState.pendingExternalBrowserUrl ?: return@LaunchedEffect
        store.consumePendingExternalBrowserUrl()
        openSafeBrowserUrl(context, url)
    }

    // Call mic/camera runtime permission coordination — strictly inspects grant results so
    // Android 14+ (targetSdk 35) never starts a microphone FGS without RECORD_AUDIO granted.
    var pendingCallAction by remember { mutableStateOf<((micGranted: Boolean, camGranted: Boolean) -> Unit)?>(null) }
    val callPermissionsLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions(),
    ) { grants ->
        val action = pendingCallAction
        pendingCallAction = null
        val micGranted = grants[Manifest.permission.RECORD_AUDIO]
            ?: (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
        val camGranted = grants[Manifest.permission.CAMERA]
            ?: (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
        action?.invoke(micGranted, camGranted)
    }

    fun openAppSettings() {
        runCatching {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", context.packageName, null),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        }
    }

    fun requestCallPermissionsAndRun(
        requireMic: Boolean = true,
        withVideo: Boolean,
        action: (effectiveVideo: Boolean) -> Unit,
    ) {
        if (uiState.isDemoMode) {
            action(withVideo)
            return
        }
        val hasMic = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val hasCam = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        val needed = buildList {
            if (requireMic && !hasMic) add(Manifest.permission.RECORD_AUDIO)
            if (withVideo && !hasCam) add(Manifest.permission.CAMERA)
        }
        if (needed.isEmpty()) {
            action(withVideo && hasCam)
        } else {
            pendingCallAction = { micGranted, camGranted ->
                if (requireMic && !micGranted) {
                    store.setErrorBanner(
                        message = "Microphone permission is required to join a call.",
                        offerOpenSettings = true,
                    )
                } else if (!requireMic && withVideo && !camGranted) {
                    store.setErrorBanner(
                        message = "Camera permission is required to turn on video.",
                        offerOpenSettings = true,
                    )
                } else {
                    if (withVideo && !camGranted) {
                        store.setErrorBanner(
                            message = "Camera permission is required to turn on video.",
                            offerOpenSettings = true,
                        )
                    }
                    // Fall back cleanly to audio-only when CAMERA was denied on a video call
                    action(withVideo && camGranted)
                }
            }
            callPermissionsLauncher.launch(needed.toTypedArray())
        }
    }

    val screenShareLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        val data = result.data
        if (result.resultCode == Activity.RESULT_OK && data != null) {
            store.startCallScreenShare(data)
        }
    }

    // Hoisted strictly above the 600dp compact/wide branch so rotating a phone across the
    // breakpoint while the system Photo/Video or File picker is open preserves the exact
    // ActivityResultRegistry launcher key and never drops the returned attachment.
    val shellScope = rememberCoroutineScope()
    val visualMediaPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia(),
    ) { uris ->
        val targetRoomId = store.consumePendingAttachRoomId()
        if (uris.isNotEmpty() && targetRoomId != null) {
            shellScope.launch {
                for (uri in uris) {
                    val picked = MediaFileHelper.copyUriToCache(context, uri) ?: continue
                    store.stagePickedFileForRoom(targetRoomId, picked)
                }
            }
        }
    }

    val fileDocumentPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        val targetRoomId = store.consumePendingAttachRoomId()
        if (uri != null && targetRoomId != null) {
            shellScope.launch {
                val picked = MediaFileHelper.copyUriToCache(context, uri) ?: return@launch
                store.stagePickedFileForRoom(targetRoomId, picked)
            }
        }
    }

    // Promote any Tablet docked Memo cleanly to full-screen if the window shrinks below 900 dp (B4).
    LaunchedEffect(breakpoint.isCompact, totalWidthDp, uiState.dockedSpaceMemoId) {
        if ((breakpoint.isCompact || totalWidthDp < 900.dp) && uiState.dockedSpaceMemoId != null) {
            store.expandDockedSpaceMemo()
        }
    }

    fun openDocumentTarget(target: FfiNotificationDocumentTarget) {
        val isMemoOrBoard = target.kind == DocumentKind.MEMO || target.kind == DocumentKind.WHITEBOARD
        if (isMemoOrBoard && !breakpoint.isCompact && !uiState.isDemoMode) {
            // Android tablet (`sw >= 600dp`): launch dedicated DocumentActivity (1 Recents entry per doc).
            val intent = DocumentActivity.createLaunchIntent(
                context = context,
                documentId = target.id,
                title = target.title,
                url = target.url,
                kind = target.kind,
            )
            val launched = runCatching { context.startActivity(intent) }.isSuccess
            if (launched) return
        }
        store.openDocument(
            target = UnifiedDocumentTarget(
                id = target.id,
                kind = target.kind,
                title = target.title,
                url = target.url,
                discussionRoomId = target.discussionRoomId,
                returnTitle = ClarityStrings.navActivity,
            ),
            isTablet = isTabletDevice,
        )
    }

    fun openNotificationTarget(
        item: FfiAlkemioNotificationItem,
        forceBrowser: Boolean = false,
    ) {
        store.markPersonalMentionOpened(item.id)
        store.markAlkemioNotificationRead(item.id)
        dispatchNotificationOpenTarget(
            item = item,
            matchedChatRoomId = store.resolveNotificationChatRoomId(item),
            experimentalSpacesEnabled = uiState.appPreferences.experimentalSpacesEnabled,
            forceBrowser = forceBrowser,
            onOpenDocument = { docTarget -> openDocumentTarget(docTarget) },
            onOpenChatRoom = { roomId, notificationId ->
                store.openChatFromNotification(roomId, notificationId)
            },
            onOpenCommentDeepLink = { roomId, messageId, title, notificationId ->
                store.openNotificationCommentContext(
                    roomId = roomId,
                    messageId = messageId,
                    title = title,
                    notificationId = notificationId,
                )
            },
            onOpenSpace = { spaceId, postId, notificationId, fallbackUrl ->
                store.openNotificationSpaceTarget(
                    spaceId = spaceId,
                    postId = postId,
                    notificationId = notificationId,
                    fallbackUrl = fallbackUrl,
                )
            },
            onOpenBrowser = { url, forced ->
                if (forced) {
                    openSafeBrowserUrl(context, url)
                } else {
                    store.openLink(url, isTablet = isTabletDevice)
                }
            },
        )
    }

    val handleOpenLink: (String) -> Unit = { rawUrl ->
        store.openLink(rawUrl, isTablet = isTabletDevice)
    }

    Box(modifier = Modifier.fillMaxSize()) {
        if (breakpoint.isCompact) {
            val saveableStateHolder = rememberSaveableStateHolder()
            val isInPushedChat = uiState.activeCompactTab == MobileRootTab.Chats && uiState.selectedRoomId != null
            val isInPushedSpace = uiState.activeCompactTab == MobileRootTab.Spaces && uiState.activeSpaceLensId != null
            val isInPushedForum = uiState.activeCompactTab == MobileRootTab.Spaces && uiState.showPlatformForum
            val isInPushedActivityDetail = uiState.activeCompactTab == MobileRootTab.Activity && uiState.selectedNotification != null

            BackHandler(
                enabled = isInPushedChat ||
                    isInPushedSpace ||
                    isInPushedForum ||
                    isInPushedActivityDetail ||
                    uiState.showActivityEarlierScreen ||
                    uiState.inspectorMode != InspectorMode.None ||
                    uiState.activeCompactTab != MobileRootTab.Chats,
            ) {
                when {
                    uiState.inspectorMode != InspectorMode.None -> store.setInspectorMode(InspectorMode.None)
                    isInPushedForum && uiState.activeSpacePost != null -> store.closeSpacePost()
                    isInPushedForum -> store.closePlatformForum()
                    isInPushedSpace && uiState.reviewModeActive -> store.setReviewModeActive(false)
                    isInPushedSpace && uiState.activeSpacePost != null -> store.closeSpacePost()
                    isInPushedSpace -> store.clearSpaceLens()
                    isInPushedChat -> store.deselectRoom()
                    isInPushedActivityDetail -> {
                        if (uiState.activityQueueActive) store.exitActivityQueue()
                        store.clearNotificationSelection()
                    }
                    uiState.showActivityEarlierScreen -> store.setActivityEarlierScreenVisible(false)
                    uiState.activeCompactTab != MobileRootTab.Chats -> store.selectCompactTab(MobileRootTab.Chats)
                }
            }

            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.surfaceCanvas)
                    .statusBarsPadding(),
            ) {
                // Docked minimized call banner inside the layout column -> pushes header/timeline down with zero overlap
                val compactMiniCall = uiState.activeCall
                if (uiState.callSurfaceMode == FfiCallSurfaceMode.MINIMIZED_CARD && compactMiniCall != null) {
                    MinimizedCallBubble(
                        call = compactMiniCall,
                        onExpand = { store.setCallStageExpanded(true) },
                        onToggleMic = { store.toggleCallMic() },
                        onLeave = { store.leaveActiveCall() },
                    )
                    HorizontalDivider(color = colors.separator)
                }
                Box(modifier = Modifier.weight(1f)) {
                    val stateKey = when {
                        isInPushedChat -> "tab-chats-timeline"
                        isInPushedSpace -> "tab-spaces-lens"
                        isInPushedActivityDetail -> "tab-activity-detail"
                        else -> "tab-${uiState.activeCompactTab.name}"
                    }
                    saveableStateHolder.SaveableStateProvider(key = stateKey) {
                        when (uiState.activeCompactTab) {
                            MobileRootTab.Chats -> {
                                if (uiState.selectedRoomId != null) {
                                    TimelinePane(
                                        uiState = uiState,
                                        breakpoint = breakpoint,
                                        onBack = { store.deselectRoom() },
                                        onToggleInfo = { store.toggleInspector(InspectorMode.RoomInfo) },
                                        onToggleSearch = { store.toggleInspector(InspectorMode.Search) },
                                        canStartCall = store.canStartCall(uiState.selectedRoom),
                                        onStartVoiceCall = {
                                            uiState.selectedRoomId?.let { rid ->
                                                requestCallPermissionsAndRun(withVideo = false) { _ ->
                                                    store.startOrJoinCall(rid, withVideo = false)
                                                }
                                            }
                                        },
                                        onStartVideoCall = {
                                            uiState.selectedRoomId?.let { rid ->
                                                requestCallPermissionsAndRun(withVideo = true) { effectiveVideo ->
                                                    store.startOrJoinCall(rid, withVideo = effectiveVideo)
                                                }
                                            }
                                        },
                                        onJoinActiveCall = {
                                            uiState.selectedRoomId?.let { rid ->
                                                requestCallPermissionsAndRun(withVideo = false) { _ ->
                                                    store.startOrJoinCall(rid, withVideo = false)
                                                }
                                            }
                                        },
                                        onComposerTextChanged = { store.updateComposerText(it) },
                                        onSendMessage = { store.sendCurrentMessage() },
                                        onSetReplyTarget = { item, quote -> store.setReplyTarget(item, quote) },
                                        onStartEditingMessage = { store.startEditingMessage(it) },
                                        onClearComposerMode = { store.clearComposerMode() },
                                        onInsertMention = { actorId, name -> store.insertMention(actorId, name) },
                                        onLaunchPhotoVideoPicker = {
                                            store.capturePendingAttachRoomId()
                                            visualMediaPickerLauncher.launch(
                                                PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo),
                                            )
                                        },
                                        onLaunchFilePicker = {
                                            store.capturePendingAttachRoomId()
                                            fileDocumentPickerLauncher.launch(arrayOf("*/*"))
                                        },
                                        onRemoveStagedAttachment = { store.removeStagedAttachment(it) },
                                        onSetRecordingVoiceNote = { store.setRecordingVoiceNote(it) },
                                        onSendVoiceNote = { p, m, s -> store.sendVoiceNote(p, m, s) },
                                        onToggleReaction = { item, emoji -> store.toggleReaction(item, emoji) },
                                        onOpenThread = { store.openThread(it) },
                                        onOpenMediaLightbox = { store.openMediaLightbox(it) },
                                        onRequestMedia = { mxc, full, r -> store.requestMedia(mxc, full, r) },
                                        onCancelMediaTransfer = { store.cancelMediaTransfer(it) },
                                        onRequestUrlPreview = { store.requestUrlPreview(it) },
                                        onOpenLink = handleOpenLink,
                                        onForwardMessage = { store.setForwardingMessage(it) },
                                        onRedactMessage = { store.redactMessage(it) },
                                        onLoadMessageReaders = { roomId, msgId -> store.loadMessageReaders(roomId, msgId) },
                                        onLoadMessageReactions = { roomId, msgId -> store.loadMessageReactions(roomId, msgId) },
                                        onClearHighlightedMessage = { store.clearHighlightedMessage() },
                                        onTimelineAtBottomChanged = { rid, atBottom -> store.setTimelineAtBottom(rid, atBottom) },
                                        onReportError = { store.setErrorBanner(it) },
                                    )
                                } else {
                                    ChatListPane(
                                        uiState = uiState,
                                        breakpoint = breakpoint,
                                        listState = chatListState,
                                        onSelectRoom = { store.selectRoom(it) },
                                        onSelectFolder = { store.selectFolder(it) },
                                        onReorderFolders = { m, t -> store.reorderChatFolders(m, t) },
                                        onOpenNewChat = { store.setNewChatSheetVisible(true) },
                                        onOpenFolderEditor = { store.setFolderEditorTarget(it) },
                                        onSearchQueryChanged = { store.updateChatListSearch(it) },
                                        onSetPinned = { id, p -> store.setPinned(id, p) },
                                        onSetMuted = { id, m -> store.setMuted(id, m) },
                                        onSetArchived = { id, a -> store.setArchived(id, a) },
                                        onSetMarkedUnread = { id, u -> store.setMarkedUnread(id, u) },
                                        onRequestAvatarMedia = { store.requestAvatarMedia(it) },
                                        onOpenProfile = { store.setProfileEditorVisible(true) },
                                    )
                                }
                            }
                            MobileRootTab.Spaces -> {
                                if (isInPushedForum) {
                                    PlatformForumScreen(
                                        uiState = uiState,
                                        isCompact = true,
                                        windowWidthDp = totalWidthDp.value.toInt(),
                                        onBack = { store.closePlatformForum() },
                                        onSelectCategory = { store.selectForumCategory(it) },
                                        onOpenPost = { store.openSpacePost(it, enterReviewMode = false) },
                                        onClosePost = { store.closeSpacePost() },
                                        onNewDiscussion = { store.openForumDiscussionComposer(it) },
                                        onReactToPost = { pid, emoji -> store.reactToPost(pid, emoji) },
                                        onOpenComments = { post ->
                                            post.room?.let { room ->
                                                store.openDiscussionRoom(
                                                    roomId = room.id,
                                                    kind = room.kind,
                                                    title = post.title,
                                                    canSend = room.canCreateMessage,
                                                    canReact = room.canReact,
                                                    openPhoneSheet = true,
                                                    ownerTag = "post",
                                                )
                                            }
                                        },
                                        onCloseDiscussion = { store.closeDiscussionRoom() },
                                        onSetPhoneDiscussionSheetVisible = { store.setPhoneDiscussionSheetVisible(it) },
                                        onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                                        onClearDiscussionQuote = { store.clearDiscussionQuote() },
                                        onSendDiscussionMessage = { store.sendDiscussionMessage() },
                                        onToggleDiscussionReaction = { item, emoji ->
                                            store.toggleDiscussionReaction(item, emoji)
                                        },
                                        onToggleWatchRoom = { rid, sid, title ->
                                            store.toggleRoomWatched(rid, sid, FfiRoomKind.COMMENTS, title)
                                        },
                                        onOpenLink = handleOpenLink,
                                    )
                                } else if (isInPushedSpace) {
                                    SpaceLensWorkspace(
                                        uiState = uiState,
                                        isCompact = true,
                                        windowWidthDp = totalWidthDp.value.toInt(),
                                        onClearLens = { store.clearSpaceLens() },
                                        onSelectSpaceLens = { store.selectSpaceLens(it) },
                                        onTogglePinSpace = { store.togglePinSpace(it) },
                                        onSelectScope = { store.setSpaceScope(it) },
                                        onSelectStage = { store.selectSpaceStage(it) },
                                        onExpandNeedsYou = { store.setSpacesNeedsYouExpanded(it) },
                                        onOpenOutline = { store.setSpaceOutlineSheetVisible(it) },
                                        onDismissWelcome = { store.dismissSpaceWelcome() },
                                        onJoinSpace = { store.joinActiveSpace() },
                                        onOpenApplyForm = { store.openSpaceApplicationDialog() },
                                        onOpenSearch = { store.openAlkemioSearch() },
                                        onCreatePost = { store.openNewPostComposer(it) },
                                        onCreateStandaloneDocument = { store.openStandaloneDocumentComposer(it) },
                                        onOpenDraft = { store.openDraftInComposer(it) },
                                        onPublishDraft = { store.publishDraftById(it, isTablet = isTabletDevice) },
                                        onDiscardDraft = { store.discardPostDraft(it) },
                                        onOpenPost = { post, review -> store.openSpacePost(post, review) },
                                        onClosePost = { store.closeSpacePost() },
                                        onAddResponse = { store.openAddResponseComposer(it) },
                                        onEditPost = { store.openEditPostComposer(it) },
                                        onSetPostStatus = { pid, ev -> store.setPostStatus(pid, ev) },
                                        onRequestDeletePost = { store.requestDeletePost(it) },
                                        onReactToPost = { pid, emoji -> store.reactToPost(pid, emoji) },
                                        onToggleWatchRoom = { rid, sid, kind, title ->
                                            store.toggleRoomWatched(rid, sid, kind, title)
                                        },
                                        onSetReviewMode = { store.setReviewModeActive(it) },
                                        onSelectReviewResponse = { store.selectReviewResponse(it) },
                                        onToggleReviewParentExpanded = { store.toggleReviewParentExpanded(it) },
                                        onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                        onSubmitPollVote = { store.submitPollVote(it) },
                                        onOpenDocument = { doc, roomId, title, postUrl ->
                                            store.openSpaceDocument(
                                                doc = doc,
                                                discussionRoomId = roomId,
                                                discussionTitle = title,
                                                returnTitle = uiState.activeSpaceSummary?.displayName,
                                                postBrowserUrl = postUrl,
                                                isTablet = isTabletDevice,
                                            )
                                        },
                                        onOpenLink = handleOpenLink,
                                        onOpenComments = { post ->
                                            post.room?.let { room ->
                                                store.openDiscussionRoom(
                                                    roomId = room.id,
                                                    kind = room.kind,
                                                    title = post.title,
                                                    canSend = room.canCreateMessage,
                                                    canReact = room.canReact,
                                                    openPhoneSheet = true,
                                                    ownerTag = "post",
                                                )
                                            }
                                        },
                                        onQuoteInDiscussion = { excerpt, post ->
                                            store.quoteInDiscussion(
                                                excerpt = excerpt,
                                                roomId = post.room?.id,
                                                kind = post.room?.kind ?: FfiRoomKind.COMMENTS,
                                                title = post.title,
                                                openPhoneSheet = true,
                                            )
                                        },
                                        onCloseDiscussion = { store.closeDiscussionRoom() },
                                        onSetPhoneDiscussionSheetVisible = { store.setPhoneDiscussionSheetVisible(it) },
                                        onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                                        onClearDiscussionQuote = { store.clearDiscussionQuote() },
                                        onSendDiscussionMessage = { store.sendDiscussionMessage() },
                                        onToggleDiscussionReaction = { item, emoji ->
                                            store.toggleDiscussionReaction(item, emoji)
                                        },
                                    )
                                } else {
                                    SpacesSwitcherScreen(
                                        uiState = uiState,
                                        onRefresh = { store.loadSpaces(refreshRemote = true) },
                                        onSelectSpace = { store.selectSpaceLens(it) },
                                        onTogglePinSpace = { store.togglePinSpace(it) },
                                        onOpenContinueWorking = { item ->
                                            store.openContinueWorkingItem(item, isTablet = isTabletDevice)
                                        },
                                        onOpenSearch = { store.openAlkemioSearch() },
                                        onOpenForum = { store.openPlatformForum() },
                                    )
                                }
                            }
                            MobileRootTab.Activity -> {
                                if (isInPushedActivityDetail) {
                                    ActivityDetailCanvas(
                                        uiState = uiState,
                                        showBackButton = true,
                                        resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                                        onBack = { store.clearNotificationSelection() },
                                        onOpenDocument = { target, notifId ->
                                            store.markPersonalMentionOpened(notifId)
                                            store.markAlkemioNotificationRead(notifId)
                                            openDocumentTarget(target)
                                        },
                                        onOpenChat = { roomId, notifId ->
                                            store.openChatFromNotification(roomId, notifId)
                                        },
                                        onOpenInBrowser = { url, notifId ->
                                            store.markPersonalMentionOpened(notifId)
                                            store.markAlkemioNotificationRead(notifId)
                                            openSafeBrowserUrl(context, url)
                                        },
                                        onOpenLink = handleOpenLink,
                                        onToggleRead = { notifId -> store.toggleNotificationRead(notifId) },
                                        onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                                        onRespondInvitation = { reqId, ev, nId ->
                                            store.respondToMembershipRequest(reqId, ev, nId)
                                        },
                                        onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                        onSubmitPollVote = { store.submitPollVote(it) },
                                        onOpenCommentContext = { rId, mId, title, nId ->
                                            store.openNotificationCommentContext(rId, mId, title, nId)
                                        },
                                        onOpenSpaceTarget = { sId, pId, nId ->
                                            store.openNotificationSpaceTarget(sId, pId, nId)
                                        },
                                        onStepQueue = { store.stepActivityQueue() },
                                        onExitQueue = { store.exitActivityQueue() },
                                    )
                                } else {
                                    ActivityFeedScreen(
                                        uiState = uiState,
                                        isCompact = true,
                                        showCloseButton = false,
                                        resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                                        onClose = {},
                                        onRefresh = { store.loadAlkemioNotifications(reset = true) },
                                        onLoadMore = { store.loadAlkemioNotifications(reset = false) },
                                        onSelectFilter = { store.setActivityFilter(it) },
                                        onSearchQueryChanged = { store.updateActivitySearchQuery(it) },
                                        onToggleStillOpenExpanded = { store.toggleActivityStillOpenExpanded() },
                                        onSetEarlierScreenVisible = { store.setActivityEarlierScreenVisible(it) },
                                        onSelectNotification = { store.selectNotification(it) },
                                        onOpenNotification = { openNotificationTarget(it) },
                                        onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                                        onToggleRead = { store.toggleNotificationRead(it) },
                                        onRespondInvitation = { reqId, ev, nId ->
                                            store.respondToMembershipRequest(reqId, ev, nId)
                                        },
                                        onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                        onSubmitPollVote = { store.submitPollVote(it) },
                                        onStartQueue = { store.startActivityQueue() },
                                        onToggleGroupExpanded = { store.toggleActivityGroupExpanded(it) },
                                        onMarkGroupRead = { store.markActivityGroupRead(it) },
                                        onReachedFinishLine = { store.markBriefingReachedFinishLine() },
                                    )
                                }
                            }
                            MobileRootTab.Settings -> {
                                SettingsScreen(
                                    uiState = uiState,
                                    showCloseButton = false,
                                    onClose = {},
                                    onOpenProfileEditor = { store.setProfileEditorVisible(true) },
                                    onUpdatePreferences = { store.updateAppPreferences(it) },
                                    onUpdateAccountPrivacy = { store.updateAccountPrivacySettings(it) },
                                    onToggleHighContrast = { store.setHighContrastEnabled(it) },
                                    onSignOut = { store.signOut() },
                                )
                            }
                        }
                    }
                }

                if (!isInPushedChat && !isInPushedSpace && !isInPushedForum && !isInPushedActivityDetail && !uiState.showActivityEarlierScreen) {
                    CompactBottomTabBar(
                        selectedTab = uiState.activeCompactTab,
                        showSpacesTab = uiState.appPreferences.experimentalSpacesEnabled,
                        chatsUnreadBadge = uiState.effectiveBadgeCount.toInt(),
                        activityUnreadBadge = uiState.activityBadgeCount.toInt(),
                        onSelectTab = { store.selectCompactTab(it) },
                    )
                }
            }

            // Phone Notification Comment Context 3-height bottom sheet (`fetchRoomMessageContext`)
            val notifDiscussion = uiState.activeDiscussion?.takeIf {
                it.ownerTag == "notification" && uiState.showPhoneDiscussionSheet
            }
            if (notifDiscussion != null) {
                PhoneDiscussionBottomSheet(
                    discussion = notifDiscussion,
                    mediaPathCache = uiState.mediaPathCache,
                    onDismiss = { store.setPhoneDiscussionSheetVisible(false) },
                    onOpenLink = handleOpenLink,
                    onComposerTextChanged = { store.updateDiscussionComposerText(it) },
                    onClearQuote = { store.clearDiscussionQuote() },
                    onSend = { store.sendDiscussionMessage() },
                    onToggleReaction = { item, emoji -> store.toggleDiscussionReaction(item, emoji) },
                )
            }

            // Phone Inspector (RoomInfo / Thread / Search) in full-width modal bottom sheet
            if (uiState.inspectorMode != InspectorMode.None) {
                ModalBottomSheet(
                    onDismissRequest = { store.setInspectorMode(InspectorMode.None) },
                    sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                    containerColor = colors.surfaceOverlay,
                ) {
                    InspectorPanel(
                        uiState = uiState,
                        showCloseButton = false,
                        onClose = { store.setInspectorMode(InspectorMode.None) },
                        onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                        onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                        onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                        onLeaveRoom = { store.leaveRoom(it.id) },
                        onThreadTextChanged = { store.updateThreadComposerText(it) },
                        onSendThreadReply = { store.sendThreadReply() },
                        onSearchInRoom = { store.searchInRoom(it) },
                        onJumpToMessage = { msgId ->
                            store.setInspectorMode(InspectorMode.None)
                            store.jumpToMessage(msgId)
                        },
                        onOpenLink = handleOpenLink,
                    )
                }
            }
        } else {
            // Medium (600–1099 dp) & Wide (>= 1100 dp) Tablet Workspace (ADR-0016 section-owned Column 3)
            val isMasterDetailActivity = breakpoint.usesMasterDetailActivity(totalWidthDp)
            val isLandscapeTablet = totalWidthDp >= 900.dp

            BackHandler(
                enabled = (!uiState.showTabletActivityFeed && uiState.inspectorMode != InspectorMode.None) ||
                    (uiState.showTabletActivityFeed && (uiState.activityQueueActive || uiState.showActivityEarlierScreen || uiState.selectedNotificationId != null)) ||
                    (uiState.showTabletSpaces && (uiState.showPlatformForum || uiState.reviewModeActive || uiState.showTabletSpacesSwitcher || (!isLandscapeTablet && uiState.activeSpacePost != null))),
            ) {
                when {
                    uiState.showTabletActivityFeed && uiState.activityQueueActive ->
                        store.exitActivityQueue()
                    uiState.showTabletActivityFeed && uiState.showActivityEarlierScreen ->
                        store.setActivityEarlierScreenVisible(false)
                    uiState.showTabletActivityFeed && uiState.selectedNotificationId != null ->
                        store.clearNotificationSelection()
                    uiState.showTabletSpaces && uiState.showPlatformForum && uiState.activeSpacePost != null ->
                        store.closeSpacePost()
                    uiState.showTabletSpaces && uiState.showPlatformForum ->
                        store.closePlatformForum()
                    uiState.showTabletSpaces && uiState.reviewModeActive ->
                        store.setReviewModeActive(false)
                    uiState.showTabletSpaces && uiState.showTabletSpacesSwitcher ->
                        store.setTabletSpacesSwitcherVisible(false)
                    uiState.showTabletSpaces && !isLandscapeTablet && uiState.activeSpacePost != null ->
                        store.closeSpacePost()
                    uiState.inspectorMode != InspectorMode.None ->
                        store.setInspectorMode(InspectorMode.None)
                }
            }

            val textInputFocusCount = remember { mutableIntStateOf(0) }
            CompositionLocalProvider(LocalTextInputFocusCount provides textInputFocusCount) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.surfaceCanvas)
                    .statusBarsPadding()
                    .navigationBarsPadding()
                    .onKeyEvent { event ->
                        // Respect command scope: `app` & `activity` shortcuts do not fire while a Memo or Whiteboard is focused.
                        if (uiState.activePhoneMemoId != null ||
                            uiState.activePhoneBoardId != null ||
                            uiState.dockedSpaceMemoId != null
                        ) {
                            return@onKeyEvent false
                        }
                        if (event.type != KeyEventType.KeyDown) return@onKeyEvent false

                        // App-scoped Ctrl shortcuts
                        if (event.isCtrlPressed && !event.isAltPressed && !event.isMetaPressed) {
                            when (event.key) {
                                Key.K -> {
                                    store.setQuickSwitcherVisible(true)
                                    return@onKeyEvent true
                                }
                                Key.Comma -> {
                                    store.setTabletSettingsVisible(true)
                                    return@onKeyEvent true
                                }
                                else -> Unit
                            }
                        }

                        // Never steal bare/Shift navigation or triage keys while any text input has focus (Opus N2).
                        if (textInputFocusCount.intValue > 0) return@onKeyEvent false

                        // Activity-scoped hardware keyboard triage (`design/commands.json`, ADR-0016)
                        val activityShortcutsActive = uiState.showTabletActivityFeed &&
                            !uiState.showQuickSwitcher &&
                            !uiState.showTabletSettingsDialog &&
                            uiState.activeCall?.stageExpanded != true
                        if (activityShortcutsActive && !event.isAltPressed && !event.isMetaPressed) {
                            when {
                                !event.isCtrlPressed && !event.isShiftPressed &&
                                    (event.key == Key.DirectionDown || event.key == Key.J) -> {
                                    store.stepNotificationSelection(+1)
                                    return@onKeyEvent true
                                }
                                !event.isCtrlPressed && !event.isShiftPressed &&
                                    (event.key == Key.DirectionUp || event.key == Key.K) -> {
                                    store.stepNotificationSelection(-1)
                                    return@onKeyEvent true
                                }
                                event.key == Key.Enter && event.isCtrlPressed -> {
                                    val selected = uiState.selectedNotification
                                    if (selected != null) {
                                        openNotificationTarget(selected, forceBrowser = true)
                                        return@onKeyEvent true
                                    }
                                }
                                event.key == Key.Enter && !event.isCtrlPressed -> {
                                    val selected = uiState.selectedNotification
                                    if (selected != null) {
                                        openNotificationTarget(selected, forceBrowser = false)
                                        return@onKeyEvent true
                                    }
                                }
                                event.key == Key.M && event.isShiftPressed && !event.isCtrlPressed -> {
                                    store.markAllAlkemioNotificationsRead()
                                    return@onKeyEvent true
                                }
                                event.key == Key.M && !event.isShiftPressed && !event.isCtrlPressed -> {
                                    if (uiState.selectedNotificationId != null) {
                                        store.toggleSelectedNotificationRead()
                                        return@onKeyEvent true
                                    }
                                }
                                event.key == Key.Escape && !event.isCtrlPressed -> {
                                    when {
                                        uiState.activityQueueActive -> {
                                            store.exitActivityQueue()
                                            return@onKeyEvent true
                                        }
                                        uiState.showActivityEarlierScreen -> {
                                            store.setActivityEarlierScreenVisible(false)
                                            return@onKeyEvent true
                                        }
                                        uiState.selectedNotificationId != null -> {
                                            store.clearNotificationSelection()
                                            return@onKeyEvent true
                                        }
                                    }
                                }
                            }
                        }

                        // Spaces Review Mode hardware keyboard shortcuts (`J`/`K` step responses, `Esc` exit; §3.2, Opus #10)
                        val reviewShortcutsActive = uiState.showTabletSpaces &&
                            uiState.reviewModeActive &&
                            !uiState.showQuickSwitcher &&
                            !uiState.showTabletSettingsDialog &&
                            uiState.activeCall?.stageExpanded != true
                        if (reviewShortcutsActive && !event.isCtrlPressed && !event.isAltPressed && !event.isMetaPressed && !event.isShiftPressed) {
                            when (event.key) {
                                Key.J, Key.DirectionDown -> {
                                    val maxIdx = (uiState.reviewModeResponses.size - 1).coerceAtLeast(0)
                                    store.selectReviewResponse((uiState.activeResponseIndex + 1).coerceAtMost(maxIdx))
                                    return@onKeyEvent true
                                }
                                Key.K, Key.DirectionUp -> {
                                    store.selectReviewResponse((uiState.activeResponseIndex - 1).coerceAtLeast(0))
                                    return@onKeyEvent true
                                }
                                Key.Escape -> {
                                    store.setReviewModeActive(false)
                                    return@onKeyEvent true
                                }
                                else -> Unit
                            }
                        }
                        false
                    },
            ) {
                Column(modifier = Modifier.fillMaxSize()) {
                    // Docked minimized call strip above the tablet multi-pane workspace -> zero overlap on headers
                    val tabletMiniCall = uiState.activeCall
                    if (uiState.callSurfaceMode == FfiCallSurfaceMode.MINIMIZED_CARD && tabletMiniCall != null) {
                        MinimizedCallBubble(
                            call = tabletMiniCall,
                            onExpand = { store.setCallStageExpanded(true) },
                            onToggleMic = { store.toggleCallMic() },
                            onLeave = { store.leaveActiveCall() },
                        )
                        HorizontalDivider(color = colors.separator)
                    }
                    Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
                        TabletNavigationRail(
                            uiState = uiState,
                            onSelectChats = { store.selectTabletSection(TabletPrimarySection.Chats) },
                            onSelectSpaces = { store.selectTabletSection(TabletPrimarySection.Spaces) },
                            onSelectPinnedSpace = { spaceId -> store.selectSpaceLens(spaceId) },
                            onSelectActivity = { store.selectTabletSection(TabletPrimarySection.Activity) },
                            onOpenSettings = { store.setTabletSettingsVisible(true) },
                            onOpenProfile = { store.setProfileEditorVisible(true) },
                        )

                        VerticalDivider(color = colors.separator)

                        if (uiState.showTabletSpaces && uiState.appPreferences.experimentalSpacesEnabled) {
                            if (uiState.showPlatformForum) {
                                PlatformForumScreen(
                                    uiState = uiState,
                                    isCompact = false,
                                    windowWidthDp = totalWidthDp.value.toInt(),
                                    onBack = { store.closePlatformForum() },
                                    onSelectCategory = { store.selectForumCategory(it) },
                                    onOpenPost = { store.openSpacePost(it, enterReviewMode = false) },
                                    onClosePost = { store.closeSpacePost() },
                                    onNewDiscussion = { store.openForumDiscussionComposer(it) },
                                    onReactToPost = { pid, emoji -> store.reactToPost(pid, emoji) },
                                    onOpenComments = { post ->
                                        post.room?.let { room ->
                                            store.openDiscussionRoom(
                                                roomId = room.id,
                                                kind = room.kind,
                                                title = post.title,
                                                canSend = room.canCreateMessage,
                                                canReact = room.canReact,
                                                openPhoneSheet = !isLandscapeTablet,
                                                ownerTag = "post",
                                            )
                                        }
                                    },
                                    onCloseDiscussion = { store.closeDiscussionRoom() },
                                    onSetPhoneDiscussionSheetVisible = { store.setPhoneDiscussionSheetVisible(it) },
                                    onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                                    onClearDiscussionQuote = { store.clearDiscussionQuote() },
                                    onSendDiscussionMessage = { store.sendDiscussionMessage() },
                                    onToggleDiscussionReaction = { item, emoji ->
                                        store.toggleDiscussionReaction(item, emoji)
                                    },
                                    onToggleWatchRoom = { rid, sid, title ->
                                        store.toggleRoomWatched(rid, sid, FfiRoomKind.COMMENTS, title)
                                    },
                                    onOpenLink = handleOpenLink,
                                    modifier = Modifier.weight(1f).fillMaxHeight(),
                                )
                            } else if (uiState.activeSpaceLensId != null) {
                                // Tablet Landscape (`docs/SPACES-UX-CONCEPT.md` §3.2, §3.3):
                                // `Rail + 360 dp Working List + Reader` — Switcher is dismissed once a Space is active,
                                // and can be toggled in the sidebar only while keeping the current Reader open!
                                val dockedMemo = uiState.dockedSpaceMemoId?.let { uiState.openMemos[it] }
                                val activeSpacePost = uiState.activeSpacePost ?: uiState.filteredSpacePosts.firstOrNull()
                                val memoOwnerPost = uiState.dockedSpaceMemoOwnerId?.let { ownerId ->
                                    uiState.spacePosts.firstOrNull { it.id == ownerId }
                                        ?: uiState.reviewModeResponses.firstOrNull { it.id == ownerId }
                                } ?: activeSpacePost
                                val openDiscussion = uiState.activeDiscussion?.takeIf {
                                    it.ownerTag != "updates" && it.ownerTag != "wopi" && it.ownerTag != "pdf"
                                }
                                SpaceLensWorkspace(
                                    uiState = uiState,
                                    isCompact = false,
                                    windowWidthDp = totalWidthDp.value.toInt(),
                                    sidebarSwitcherContent = { mod ->
                                        SpacesSwitcherScreen(
                                            uiState = uiState,
                                            onRefresh = { store.loadSpaces(refreshRemote = true) },
                                            onSelectSpace = { store.selectSpaceLens(it) },
                                            onTogglePinSpace = { store.togglePinSpace(it) },
                                            onOpenContinueWorking = { item ->
                                                store.openContinueWorkingItem(item, isTablet = isTabletDevice)
                                            },
                                            onOpenSearch = { store.openAlkemioSearch() },
                                            onOpenForum = { store.openPlatformForum() },
                                            modifier = mod,
                                        )
                                    },
                                    onClearLens = { store.clearSpaceLens() },
                                    onSelectSpaceLens = { store.selectSpaceLens(it) },
                                    onTogglePinSpace = { store.togglePinSpace(it) },
                                    onSelectScope = { store.setSpaceScope(it) },
                                    onSelectStage = { store.selectSpaceStage(it) },
                                    onExpandNeedsYou = { store.setSpacesNeedsYouExpanded(it) },
                                    onOpenOutline = { store.setSpaceOutlineSheetVisible(it) },
                                    onDismissWelcome = { store.dismissSpaceWelcome() },
                                    onJoinSpace = { store.joinActiveSpace() },
                                    onOpenApplyForm = { store.openSpaceApplicationDialog() },
                                    onOpenSearch = { store.openAlkemioSearch() },
                                    onCreatePost = { store.openNewPostComposer(it) },
                                    onCreateStandaloneDocument = { store.openStandaloneDocumentComposer(it) },
                                    onOpenDraft = { store.openDraftInComposer(it) },
                                    onPublishDraft = { store.publishDraftById(it, isTablet = isTabletDevice) },
                                    onDiscardDraft = { store.discardPostDraft(it) },
                                    onOpenPost = { post, review -> store.openSpacePost(post, review) },
                                    onClosePost = { store.closeSpacePost() },
                                    onAddResponse = { store.openAddResponseComposer(it) },
                                    onEditPost = { store.openEditPostComposer(it) },
                                    onSetPostStatus = { pid, ev -> store.setPostStatus(pid, ev) },
                                    onRequestDeletePost = { store.requestDeletePost(it) },
                                    onReactToPost = { pid, emoji -> store.reactToPost(pid, emoji) },
                                    onToggleWatchRoom = { rid, sid, kind, title ->
                                        store.toggleRoomWatched(rid, sid, kind, title)
                                    },
                                    onSetReviewMode = { store.setReviewModeActive(it) },
                                    onSelectReviewResponse = { store.selectReviewResponse(it) },
                                    onToggleReviewParentExpanded = { store.toggleReviewParentExpanded(it) },
                                    onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                    onSubmitPollVote = { store.submitPollVote(it) },
                                    onOpenDocument = { doc, roomId, title, postUrl ->
                                        store.openSpaceDocument(
                                            doc = doc,
                                            discussionRoomId = roomId,
                                            discussionTitle = title,
                                            returnTitle = uiState.activeSpaceSummary?.displayName,
                                            postBrowserUrl = postUrl,
                                            isTablet = isTabletDevice,
                                        )
                                    },
                                    onDockMemo = if (isLandscapeTablet) {
                                        { doc ->
                                            val ownerId = uiState.spacePosts.firstOrNull { it.document?.id == doc.id }?.id
                                                ?: uiState.reviewModeResponses.firstOrNull { it.document?.id == doc.id }?.id
                                                ?: activeSpacePost?.id
                                            store.toggleDockSpaceMemo(
                                                documentId = doc.id,
                                                title = doc.title,
                                                browserUrl = doc.url,
                                                ownerPostId = ownerId,
                                            )
                                        }
                                    } else {
                                        null
                                    },
                                    dockedMemoContent = if (dockedMemo != null) {
                                        { mod, isOverlayDiscussionOpen, onToggleOverlayDiscussion ->
                                            MemoEditorScreen(
                                                memo = dockedMemo,
                                                store = store,
                                                isTablet = true,
                                                isDocked = true,
                                                discussionCount = openDiscussion?.timeline?.size
                                                    ?: memoOwnerPost?.room?.messageCount?.toInt(),
                                                isDiscussionVisible = if (onToggleOverlayDiscussion != null) {
                                                    isOverlayDiscussionOpen
                                                } else {
                                                    openDiscussion != null
                                                },
                                                onToggleDiscussion = {
                                                    if (onToggleOverlayDiscussion != null) {
                                                        if (isOverlayDiscussionOpen) {
                                                            onToggleOverlayDiscussion()
                                                            store.closeDiscussionRoom()
                                                        } else if (openDiscussion == null) {
                                                            val room = memoOwnerPost?.room
                                                            if (room != null) {
                                                                store.openDiscussionRoom(
                                                                    roomId = room.id,
                                                                    kind = room.kind,
                                                                    title = memoOwnerPost.title,
                                                                    canSend = room.canCreateMessage,
                                                                    canReact = room.canReact,
                                                                    openPhoneSheet = false,
                                                                    ownerTag = "post",
                                                                )
                                                            }
                                                        } else {
                                                            onToggleOverlayDiscussion()
                                                        }
                                                    } else if (openDiscussion != null) {
                                                        store.closeDiscussionRoom()
                                                    } else {
                                                        val room = memoOwnerPost?.room
                                                        if (room != null) {
                                                            store.openDiscussionRoom(
                                                                roomId = room.id,
                                                                kind = room.kind,
                                                                title = memoOwnerPost.title,
                                                                canSend = room.canCreateMessage,
                                                                canReact = room.canReact,
                                                                openPhoneSheet = false,
                                                                ownerTag = "post",
                                                            )
                                                        }
                                                    }
                                                },
                                                onClose = { store.closeDockedSpaceMemo() },
                                                onPopout = {
                                                    if (uiState.isDemoMode) {
                                                        store.expandDockedSpaceMemo()
                                                    } else {
                                                        val handoverToken = store.popOutDockedSpaceMemo()
                                                        if (handoverToken != null) {
                                                            val intent = DocumentActivity.createLaunchIntent(
                                                                context = context,
                                                                documentId = dockedMemo.documentId,
                                                                title = dockedMemo.title,
                                                                url = dockedMemo.browserUrl,
                                                                kind = DocumentKind.MEMO,
                                                                handoverHolderId = handoverToken,
                                                            )
                                                            val launched = runCatching { context.startActivity(intent) }.isSuccess
                                                            if (!launched) {
                                                                store.promoteMemoHandoverToOverlay(dockedMemo.documentId, handoverToken)
                                                            }
                                                        }
                                                    }
                                                },
                                                modifier = mod,
                                            )
                                        }
                                    } else {
                                        null
                                    },
                                    onOpenLink = handleOpenLink,
                                    onOpenComments = { post ->
                                        post.room?.let { room ->
                                            store.openDiscussionRoom(
                                                roomId = room.id,
                                                kind = room.kind,
                                                title = post.title,
                                                canSend = room.canCreateMessage,
                                                canReact = room.canReact,
                                                openPhoneSheet = !isLandscapeTablet,
                                                ownerTag = if (uiState.reviewModeActive) "response" else "post",
                                            )
                                        }
                                    },
                                    onQuoteInDiscussion = { excerpt, post ->
                                        store.quoteInDiscussion(
                                            excerpt = excerpt,
                                            roomId = post.room?.id,
                                            kind = post.room?.kind ?: FfiRoomKind.COMMENTS,
                                            title = post.title,
                                            openPhoneSheet = !isLandscapeTablet,
                                        )
                                    },
                                    onCloseDiscussion = { store.closeDiscussionRoom() },
                                    onSetPhoneDiscussionSheetVisible = { store.setPhoneDiscussionSheetVisible(it) },
                                    onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                                    onClearDiscussionQuote = { store.clearDiscussionQuote() },
                                    onSendDiscussionMessage = { store.sendDiscussionMessage() },
                                    onToggleDiscussionReaction = { item, emoji ->
                                        store.toggleDiscussionReaction(item, emoji)
                                    },
                                    modifier = Modifier.weight(1f).fillMaxHeight(),
                                )
                            } else {
                                // Cold launch with no active Space: Switcher in sidebar + one quiet empty state in canvas (§3.2)
                                Box(
                                    modifier = Modifier
                                        .width(360.dp)
                                        .fillMaxHeight(),
                                ) {
                                    SpacesSwitcherScreen(
                                        uiState = uiState,
                                        onRefresh = { store.loadSpaces(refreshRemote = true) },
                                        onSelectSpace = { store.selectSpaceLens(it) },
                                        onTogglePinSpace = { store.togglePinSpace(it) },
                                        onOpenContinueWorking = { item ->
                                            store.openContinueWorkingItem(item, isTablet = isTabletDevice)
                                        },
                                        onOpenSearch = { store.openAlkemioSearch() },
                                        onOpenForum = { store.openPlatformForum() },
                                    )
                                }

                                VerticalDivider(color = colors.separator)

                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxHeight()
                                        .background(colors.surfaceCanvas)
                                        .padding(ClaritySpace.s24.dp),
                                ) {
                                    Column(
                                        horizontalAlignment = Alignment.CenterHorizontally,
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        ClarityIconView(
                                            icon = ClarityIcon.NavSpaces,
                                            size = 30.dp,
                                            tint = colors.accentText,
                                        )
                                        Text(
                                            text = ClarityStrings.spacesTitle,
                                            style = ClarityTheme.typography.title,
                                            color = colors.textPrimary,
                                        )
                                        Text(
                                            text = if (uiState.pinnedSpaces.isNotEmpty()) {
                                                ClarityStrings.spacesOtherSpaces
                                            } else {
                                                ClarityStrings.spacesAllMySpaces
                                            },
                                            style = ClarityTheme.typography.secondary,
                                            color = colors.textSecondary,
                                        )
                                    }
                                }
                            }
                        } else if (uiState.showTabletActivityFeed) {
                            // ADR-0016: Activity owns Columns 2 & 3 cleanly — never leaks stale Chat timeline or Inspector.
                            if (isMasterDetailActivity) {
                                Box(
                                    modifier = Modifier
                                        .width(breakpoint.sidebarWidth(totalWidthDp))
                                        .fillMaxHeight(),
                                ) {
                                    ActivityFeedScreen(
                                        uiState = uiState,
                                        isCompact = false,
                                        showCloseButton = false,
                                        resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                                        onClose = { store.setTabletActivityFeedVisible(false) },
                                        onRefresh = { store.loadAlkemioNotifications(reset = true) },
                                        onLoadMore = { store.loadAlkemioNotifications(reset = false) },
                                        onSelectFilter = { store.setActivityFilter(it) },
                                        onSearchQueryChanged = { store.updateActivitySearchQuery(it) },
                                        onToggleStillOpenExpanded = { store.toggleActivityStillOpenExpanded() },
                                        onSetEarlierScreenVisible = { store.setActivityEarlierScreenVisible(it) },
                                        onSelectNotification = { store.selectNotification(it) },
                                        onOpenNotification = { openNotificationTarget(it) },
                                        onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                                        onToggleRead = { store.toggleNotificationRead(it) },
                                        onRespondInvitation = { reqId, ev, nId ->
                                            store.respondToMembershipRequest(reqId, ev, nId)
                                        },
                                        onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                        onSubmitPollVote = { store.submitPollVote(it) },
                                        onStartQueue = { store.startActivityQueue() },
                                        onToggleGroupExpanded = { store.toggleActivityGroupExpanded(it) },
                                        onMarkGroupRead = { store.markActivityGroupRead(it) },
                                        onReachedFinishLine = { store.markBriefingReachedFinishLine() },
                                    )
                                }

                                VerticalDivider(color = colors.separator)

                                ActivityDetailCanvas(
                                    uiState = uiState,
                                    showBackButton = false,
                                    resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                                    onBack = { store.clearNotificationSelection() },
                                    onOpenDocument = { target, notifId ->
                                        store.markPersonalMentionOpened(notifId)
                                        store.markAlkemioNotificationRead(notifId)
                                        openDocumentTarget(target)
                                    },
                                    onOpenChat = { roomId, notifId ->
                                        store.openChatFromNotification(roomId, notifId)
                                    },
                                    onOpenInBrowser = { url, notifId ->
                                        store.markPersonalMentionOpened(notifId)
                                        store.markAlkemioNotificationRead(notifId)
                                        openSafeBrowserUrl(context, url)
                                    },
                                    onOpenLink = handleOpenLink,
                                    onToggleRead = { notifId -> store.toggleNotificationRead(notifId) },
                                    onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                                    onRespondInvitation = { reqId, ev, nId ->
                                        store.respondToMembershipRequest(reqId, ev, nId)
                                    },
                                    onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                    onSubmitPollVote = { store.submitPollVote(it) },
                                    onOpenCommentContext = { rId, mId, title, nId ->
                                        store.openNotificationCommentContext(rId, mId, title, nId)
                                    },
                                    onOpenSpaceTarget = { sId, pId, nId ->
                                        store.openNotificationSpaceTarget(sId, pId, nId)
                                    },
                                    onStepQueue = { store.stepActivityQueue() },
                                    onExitQueue = { store.exitActivityQueue() },
                                    modifier = Modifier.weight(1f).fillMaxHeight(),
                                )

                                val tabletNotifDiscussion = uiState.activeDiscussion?.takeIf {
                                    it.ownerTag == "notification"
                                }
                                if (tabletNotifDiscussion != null) {
                                    VerticalDivider(color = colors.separator)
                                    DiscussionPanel(
                                        discussion = tabletNotifDiscussion,
                                        mediaPathCache = uiState.mediaPathCache,
                                        showHeader = true,
                                        showCloseButton = true,
                                        onClose = { store.closeDiscussionRoom() },
                                        onOpenLink = handleOpenLink,
                                        onComposerTextChanged = { store.updateDiscussionComposerText(it) },
                                        onClearQuote = { store.clearDiscussionQuote() },
                                        onSend = { store.sendDiscussionMessage() },
                                        onToggleReaction = { item, emoji ->
                                            store.toggleDiscussionReaction(item, emoji)
                                        },
                                        modifier = Modifier
                                            .width(340.dp)
                                            .fillMaxHeight(),
                                    )
                                }
                            } else {
                                // Medium (600–839 dp): Full-width Activity list + slide-over detail sheet below
                                ActivityFeedScreen(
                                    uiState = uiState,
                                    isCompact = false,
                                    showCloseButton = false,
                                    resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                                    onClose = { store.setTabletActivityFeedVisible(false) },
                                    onRefresh = { store.loadAlkemioNotifications(reset = true) },
                                    onLoadMore = { store.loadAlkemioNotifications(reset = false) },
                                    onSelectFilter = { store.setActivityFilter(it) },
                                    onSearchQueryChanged = { store.updateActivitySearchQuery(it) },
                                    onToggleStillOpenExpanded = { store.toggleActivityStillOpenExpanded() },
                                    onSetEarlierScreenVisible = { store.setActivityEarlierScreenVisible(it) },
                                    onSelectNotification = { store.selectNotification(it) },
                                    onOpenNotification = { openNotificationTarget(it) },
                                    onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                                    onToggleRead = { store.toggleNotificationRead(it) },
                                    onRespondInvitation = { reqId, ev, nId ->
                                        store.respondToMembershipRequest(reqId, ev, nId)
                                    },
                                    onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                                    onSubmitPollVote = { store.submitPollVote(it) },
                                    onStartQueue = { store.startActivityQueue() },
                                    onToggleGroupExpanded = { store.toggleActivityGroupExpanded(it) },
                                    onMarkGroupRead = { store.markActivityGroupRead(it) },
                                    onReachedFinishLine = { store.markBriefingReachedFinishLine() },
                                    modifier = Modifier.weight(1f).fillMaxHeight(),
                                )
                            }
                        } else {
                            Box(
                                modifier = Modifier
                                    .width(breakpoint.sidebarWidth(totalWidthDp))
                                    .fillMaxHeight(),
                            ) {
                                ChatListPane(
                                    uiState = uiState,
                                    breakpoint = breakpoint,
                                    listState = chatListState,
                                    onSelectRoom = { store.selectRoom(it) },
                                    onSelectFolder = { store.selectFolder(it) },
                                    onReorderFolders = { m, t -> store.reorderChatFolders(m, t) },
                                    onOpenNewChat = { store.setNewChatSheetVisible(true) },
                                    onOpenFolderEditor = { store.setFolderEditorTarget(it) },
                                    onSearchQueryChanged = { store.updateChatListSearch(it) },
                                    onSetPinned = { id, p -> store.setPinned(id, p) },
                                    onSetMuted = { id, m -> store.setMuted(id, m) },
                                    onSetArchived = { id, a -> store.setArchived(id, a) },
                                    onSetMarkedUnread = { id, u -> store.setMarkedUnread(id, u) },
                                    onRequestAvatarMedia = { store.requestAvatarMedia(it) },
                                    onOpenProfile = { store.setProfileEditorVisible(true) },
                                )
                            }

                            VerticalDivider(color = colors.separator)

                            TimelinePane(
                                uiState = uiState,
                                breakpoint = breakpoint,
                                onBack = null,
                                onToggleInfo = { store.toggleInspector(InspectorMode.RoomInfo) },
                                onToggleSearch = { store.toggleInspector(InspectorMode.Search) },
                                canStartCall = store.canStartCall(uiState.selectedRoom),
                                onStartVoiceCall = {
                                    uiState.selectedRoomId?.let { rid ->
                                        requestCallPermissionsAndRun(withVideo = false) { _ ->
                                            store.startOrJoinCall(rid, withVideo = false)
                                        }
                                    }
                                },
                                onStartVideoCall = {
                                    uiState.selectedRoomId?.let { rid ->
                                        requestCallPermissionsAndRun(withVideo = true) { effectiveVideo ->
                                            store.startOrJoinCall(rid, withVideo = effectiveVideo)
                                        }
                                    }
                                },
                                onJoinActiveCall = {
                                    uiState.selectedRoomId?.let { rid ->
                                        requestCallPermissionsAndRun(withVideo = false) { _ ->
                                            store.startOrJoinCall(rid, withVideo = false)
                                        }
                                    }
                                },
                                onComposerTextChanged = { store.updateComposerText(it) },
                                onSendMessage = { store.sendCurrentMessage() },
                                onSetReplyTarget = { item, quote -> store.setReplyTarget(item, quote) },
                                onStartEditingMessage = { store.startEditingMessage(it) },
                                onClearComposerMode = { store.clearComposerMode() },
                                onInsertMention = { actorId, name -> store.insertMention(actorId, name) },
                                onLaunchPhotoVideoPicker = {
                                    store.capturePendingAttachRoomId()
                                    visualMediaPickerLauncher.launch(
                                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo),
                                    )
                                },
                                onLaunchFilePicker = {
                                    store.capturePendingAttachRoomId()
                                    fileDocumentPickerLauncher.launch(arrayOf("*/*"))
                                },
                                onRemoveStagedAttachment = { store.removeStagedAttachment(it) },
                                onSetRecordingVoiceNote = { store.setRecordingVoiceNote(it) },
                                onSendVoiceNote = { p, m, s -> store.sendVoiceNote(p, m, s) },
                                onToggleReaction = { item, emoji -> store.toggleReaction(item, emoji) },
                                onOpenThread = { store.openThread(it) },
                                onOpenMediaLightbox = { store.openMediaLightbox(it) },
                                onRequestMedia = { mxc, full, r -> store.requestMedia(mxc, full, r) },
                                onCancelMediaTransfer = { store.cancelMediaTransfer(it) },
                                onRequestUrlPreview = { store.requestUrlPreview(it) },
                                onOpenLink = handleOpenLink,
                                onForwardMessage = { store.setForwardingMessage(it) },
                                onRedactMessage = { store.redactMessage(it) },
                                onLoadMessageReaders = { roomId, msgId -> store.loadMessageReaders(roomId, msgId) },
                                onLoadMessageReactions = { roomId, msgId -> store.loadMessageReactions(roomId, msgId) },
                                onClearHighlightedMessage = { store.clearHighlightedMessage() },
                                onTimelineAtBottomChanged = { rid, atBottom -> store.setTimelineAtBottom(rid, atBottom) },
                                onReportError = { store.setErrorBanner(it) },
                                modifier = Modifier.weight(1f),
                            )

                            if (breakpoint.usesDockedInspector && uiState.inspectorMode != InspectorMode.None) {
                                VerticalDivider(color = colors.separator)
                                InspectorPanel(
                                    uiState = uiState,
                                    showCloseButton = true,
                                    onClose = { store.setInspectorMode(InspectorMode.None) },
                                    onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                                    onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                                    onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                                    onLeaveRoom = { store.leaveRoom(it.id) },
                                    onThreadTextChanged = { store.updateThreadComposerText(it) },
                                    onSendThreadReply = { store.sendThreadReply() },
                                    onSearchInRoom = { store.searchInRoom(it) },
                                    onJumpToMessage = { store.jumpToMessage(it) },
                                    onOpenLink = handleOpenLink,
                                    modifier = Modifier
                                        .width(340.dp)
                                        .fillMaxHeight()
                                        .background(colors.surfaceSidebar),
                                )
                            }
                        }
                    }
                }

                // Medium (600–839 dp) Activity Detail slide-over sheet
                if (uiState.showTabletActivityFeed && !isMasterDetailActivity && uiState.selectedNotification != null) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color.Black.copy(alpha = 0.28f))
                            .clickable { store.clearNotificationSelection() },
                    ) {
                        ActivityDetailCanvas(
                            uiState = uiState,
                            showBackButton = true,
                            resolveChatRoomId = { store.resolveNotificationChatRoomId(it) },
                            onBack = {
                                if (uiState.activityQueueActive) store.exitActivityQueue()
                                store.clearNotificationSelection()
                            },
                            onOpenDocument = { target, notifId ->
                                store.markPersonalMentionOpened(notifId)
                                store.markAlkemioNotificationRead(notifId)
                                openDocumentTarget(target)
                            },
                            onOpenChat = { roomId, notifId ->
                                store.openChatFromNotification(roomId, notifId)
                            },
                            onOpenInBrowser = { url, notifId ->
                                store.markPersonalMentionOpened(notifId)
                                store.markAlkemioNotificationRead(notifId)
                                openSafeBrowserUrl(context, url)
                            },
                            onOpenLink = handleOpenLink,
                            onToggleRead = { notifId -> store.toggleNotificationRead(notifId) },
                            onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                            onRespondInvitation = { reqId, ev, nId ->
                                store.respondToMembershipRequest(reqId, ev, nId)
                            },
                            onTogglePollOption = { pid, oid -> store.togglePollOptionDraft(pid, oid) },
                            onSubmitPollVote = { store.submitPollVote(it) },
                            onOpenCommentContext = { rId, mId, title, nId ->
                                store.openNotificationCommentContext(rId, mId, title, nId)
                            },
                            onOpenSpaceTarget = { sId, pId, nId ->
                                store.openNotificationSpaceTarget(sId, pId, nId)
                            },
                            onStepQueue = { store.stepActivityQueue() },
                            onExitQueue = { store.exitActivityQueue() },
                            modifier = Modifier
                                .align(Alignment.CenterEnd)
                                .width((totalWidthDp * 0.78f).coerceIn(380.dp, 560.dp))
                                .fillMaxHeight()
                                .background(colors.surfaceCanvas)
                                .clickable(enabled = false, onClick = {}),
                        )
                    }
                }

                if (!uiState.showTabletActivityFeed &&
                    breakpoint.usesSlideOverInspector &&
                    uiState.inspectorMode != InspectorMode.None
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color.Black.copy(alpha = 0.28f))
                            .clickable { store.setInspectorMode(InspectorMode.None) },
                    ) {
                        InspectorPanel(
                            uiState = uiState,
                            showCloseButton = true,
                            onClose = { store.setInspectorMode(InspectorMode.None) },
                            onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                            onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                            onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                            onLeaveRoom = { store.leaveRoom(it.id) },
                            onThreadTextChanged = { store.updateThreadComposerText(it) },
                            onSendThreadReply = { store.sendThreadReply() },
                            onSearchInRoom = { store.searchInRoom(it) },
                            onJumpToMessage = { store.jumpToMessage(it) },
                            onOpenLink = handleOpenLink,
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
            }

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
                            onOpenProfileEditor = { store.setProfileEditorVisible(true) },
                            onUpdatePreferences = { store.updateAppPreferences(it) },
                            onUpdateAccountPrivacy = { store.updateAccountPrivacySettings(it) },
                            onToggleHighContrast = { store.setHighContrastEnabled(it) },
                            onSignOut = {
                                store.setTabletSettingsVisible(false)
                                store.signOut()
                            },
                        )
                    }
                }
            }

            if (uiState.showQuickSwitcher) {
                QuickSwitcherDialog(
                    uiState = uiState,
                    onQueryChanged = { store.searchQuickSwitcher(it) },
                    onSelectRoom = { roomId ->
                        store.setQuickSwitcherVisible(false)
                        store.selectRoom(roomId)
                    },
                    onSelectFolder = { folderId ->
                        store.setQuickSwitcherVisible(false)
                        store.selectFolder(folderId)
                    },
                    onDismiss = { store.setQuickSwitcherVisible(false) },
                )
            }
        }

        // Cross-breakpoint sheets & full-screen overlays
        if (uiState.showNewChatSheet) {
            NewChatBottomSheet(
                uiState = uiState,
                onSearchUsers = { store.searchDirectoryUsers(it) },
                onStartDirect = { store.openOrCreateDirectChat(it) },
                onCreateGroup = { name, topic, ids -> store.createGroupChat(name, topic, ids) },
                onDismiss = { store.setNewChatSheetVisible(false) },
            )
        }

        uiState.folderEditorTarget?.let { target ->
            FolderEditorBottomSheet(
                target = target,
                uiState = uiState,
                onCreate = { title, emoji, rooms -> store.createChatFolder(title, emoji, rooms) },
                onUpdate = { id, title, emoji, hidden, unread, rooms ->
                    store.updateChatFolder(id, title, emoji, hidden, unread, rooms)
                },
                onDelete = { store.deleteChatFolder(it) },
                onDismiss = { store.setFolderEditorTarget(null) },
            )
        }

        if (uiState.showProfileEditorSheet) {
            ProfileEditorBottomSheet(
                uiState = uiState,
                onSaveProfile = { name, tag, bio -> store.updateMyProfile(name, tag, bio) },
                onUploadAvatar = { bytes, mime, fn -> store.uploadMyAvatar(bytes, mime, fn) },
                onRemoveAvatar = { store.removeMyAvatar() },
                onError = { store.setErrorBanner(it) },
                onDismiss = { store.setProfileEditorVisible(false) },
            )
        }

        uiState.forwardingMessage?.let { msg ->
            ForwardMessageBottomSheet(
                rooms = uiState.allNonArchivedRooms,
                mediaPathCache = uiState.mediaPathCache,
                onSelectTargetRoom = { targetRoomId -> store.forwardMessage(msg, targetRoomId) },
                onDismiss = { store.setForwardingMessage(null) },
            )
        }

        uiState.lightboxState?.let { lb ->
            MediaLightboxOverlay(
                state = lb,
                mediaPathCache = uiState.mediaPathCache,
                onPageChanged = { store.setLightboxIndex(it) },
                onRequestMedia = { mxc, r -> store.requestMedia(mxc, fullSize = true, roomId = r) },
                onDismiss = { store.closeMediaLightbox() },
            )
        }

        // Spaces Phase 2 overlays: Post/Response Composer, Delete Confirm, Space Application Form, Scoped Search (WP-M7-2b)
        uiState.postComposer?.let { composer ->
            PostComposerSheet(
                composer = composer,
                isCompact = breakpoint.isCompact,
                onUpdate = { store.updatePostComposer(it) },
                onSaveDraft = { store.saveCurrentDraftNow(closeAfter = false) },
                onDiscardDraft = { store.discardPostDraft(composer.draftId) },
                onSubmit = { store.submitPostComposer(isTablet = isTabletDevice) },
                onDismiss = { store.dismissPostComposer() },
            )
        }

        uiState.postDeleteConfirmTarget?.let { target ->
            PostDeleteConfirmDialog(
                post = target,
                onConfirm = { store.confirmDeletePost() },
                onDismiss = { store.cancelDeletePost() },
            )
        }

        uiState.spaceApplicationDialog?.let { appState ->
            SpaceApplicationSheet(
                state = appState,
                isCompact = breakpoint.isCompact,
                onAnswerChanged = { q, v -> store.updateSpaceApplicationAnswer(q, v) },
                onSubmit = { store.submitSpaceApplication() },
                onDismiss = { store.dismissSpaceApplicationDialog() },
            )
        }

        if (uiState.alkemioSearch.visible) {
            AlkemioSearchOverlay(
                search = uiState.alkemioSearch,
                activeSpaceName = uiState.activeSpaceSummary?.displayName,
                activeStageName = uiState.activeSpaceDetail?.stages
                    ?.firstOrNull { it.id == (uiState.activeSpaceStageId ?: uiState.activeSpaceDetail.currentStageId) }
                    ?.name,
                isCompact = breakpoint.isCompact,
                onQueryChanged = { store.updateAlkemioSearchQuery(it) },
                onSelectScope = { store.setAlkemioSearchScope(it) },
                onSelectCategory = { store.setAlkemioSearchCategory(it) },
                onLoadMore = { store.executeAlkemioSearch(loadMore = true) },
                onOpenHit = { hit -> store.openAlkemioSearchHit(hit, isTablet = isTabletDevice) },
                onDismiss = { store.closeAlkemioSearch() },
            )
        }

        // Full-screen Native Memo Editor (phone push or tablet demo preview; live tablets use DocumentActivity)
        val activeMemo = uiState.activePhoneMemoId?.let { uiState.openMemos[it] }
        if (activeMemo != null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.surfaceCanvas)
                    .statusBarsPadding()
                    .navigationBarsPadding(),
            ) {
                MemoEditorScreen(
                    memo = activeMemo,
                    store = store,
                    isTablet = breakpoint != ClarityBreakpoint.Compact,
                    onClose = { store.closeMemoDocument(activeMemo.documentId, surfaceHolder = MEMO_HOLDER_PHONE_OVERLAY) },
                )
            }
        }

        // Full-screen Isolated Collabora Office (WOPI) WebView overlay (ADR-0018)
        val activeWopi = uiState.activeWopiDocument
        if (activeWopi != null) {
            BackHandler(enabled = true) {
                store.closeWopiDocument()
            }
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.surfaceCanvas)
                    .statusBarsPadding()
                    .navigationBarsPadding(),
            ) {
                CollaboraOfficeScreen(
                    wopi = activeWopi,
                    activeDiscussion = uiState.activeDiscussion?.takeIf { it.ownerTag == "wopi" },
                    mediaPathCache = uiState.mediaPathCache,
                    isCompact = breakpoint.isCompact,
                    isDemoMode = uiState.isDemoMode,
                    onClose = { store.closeWopiDocument() },
                    onReload = { store.reloadWopiDocument() },
                    onToggleDiscussion = { store.toggleWopiDiscussion(isCompact = breakpoint.isCompact) },
                    onOpenLink = handleOpenLink,
                    onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                    onSendDiscussionMessage = { store.sendDiscussionMessage() },
                    onToggleDiscussionReaction = { item, emoji -> store.toggleDiscussionReaction(item, emoji) },
                )
            }
        }

        // Full-screen Native In-App PDF Viewer overlay (`WP-M7-1c`, zero web-client fallback)
        val activePdf = uiState.activePdfDocument
        if (activePdf != null) {
            BackHandler(enabled = true) {
                store.closePdfDocument()
            }
            key(activePdf.documentId) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(colors.surfaceCanvas)
                        .statusBarsPadding()
                        .navigationBarsPadding(),
                ) {
                    PdfDocumentScreen(
                        pdf = activePdf,
                        activeDiscussion = uiState.activeDiscussion?.takeIf { it.ownerTag == "pdf" },
                        mediaPathCache = uiState.mediaPathCache,
                        isCompact = breakpoint.isCompact,
                        isDemoMode = uiState.isDemoMode,
                        onClose = { store.closePdfDocument() },
                        onReload = { store.reloadPdfDocument() },
                        onDismissReloadError = { store.dismissPdfReloadError() },
                        onToggleDiscussion = { store.togglePdfDiscussion(isCompact = breakpoint.isCompact) },
                        onOpenLink = handleOpenLink,
                        onDiscussionComposerChanged = { store.updateDiscussionComposerText(it) },
                        onSendDiscussionMessage = { store.sendDiscussionMessage() },
                        onToggleDiscussionReaction = { item, emoji -> store.toggleDiscussionReaction(item, emoji) },
                    )
                }
            }
        }

        // Full-screen Native Whiteboard Viewer (phone push or tablet demo preview; live tablets use DocumentActivity)
        val activeBoard = uiState.activePhoneBoardId?.let { uiState.openBoards[it] }
        if (activeBoard != null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.surfaceCanvas)
                    .statusBarsPadding()
                    .navigationBarsPadding(),
            ) {
                WhiteboardViewerScreen(
                    board = activeBoard,
                    store = store,
                    isTablet = isTabletDevice,
                    onClose = { store.closeWhiteboardDocument(activeBoard.documentId) },
                )
            }
        }

        // Single-surface LiveKit Call Stage overlay (MINIMIZED_CARD is docked inside layout Columns above)
        val activeCall = uiState.activeCall
        if (uiState.callSurfaceMode == FfiCallSurfaceMode.STAGE && activeCall != null) {
            CallStageScreen(
                call = activeCall,
                isDemoMode = uiState.isDemoMode,
                mediaPathCache = uiState.mediaPathCache,
                isWideTablet = !breakpoint.isCompact,
                isCallChatVisible = uiState.isCallChatVisible,
                callRoomTimeline = uiState.callRoomTimeline,
                callRoomUnreadCount = uiState.callRoomUnreadCount,
                callChatComposerText = uiState.callChatComposerText,
                isSendingCallChatMessage = uiState.isSendingCallChatMessage,
                myActorId = uiState.myProfile?.id,
                onToggleCallChat = { store.toggleCallChat() },
                onCallChatComposerTextChanged = { store.updateCallChatComposerText(it) },
                onSendCallChatMessage = { store.sendCallRoomMessage() },
                onMinimize = { store.setCallStageExpanded(false) },
                onToggleMic = { store.toggleCallMic() },
                onToggleCamera = {
                    if (!activeCall.isCameraEnabled) {
                        requestCallPermissionsAndRun(requireMic = false, withVideo = true) { effectiveVideo ->
                            if (effectiveVideo) store.toggleCallCamera()
                        }
                    } else {
                        store.toggleCallCamera()
                    }
                },
                onFlipCamera = { store.flipCallCamera() },
                onSelectAudioRoute = { store.selectCallAudioRoute(it) },
                onToggleScreenShare = {
                    if (activeCall.isScreenSharing) {
                        store.stopCallScreenShare()
                    } else if (uiState.isDemoMode) {
                        store.startCallScreenShare(android.content.Intent())
                    } else {
                        val mgr = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
                        if (mgr != null) {
                            screenShareLauncher.launch(mgr.createScreenCaptureIntent())
                        }
                    }
                },
                onSetLayoutMode = { store.setCallLayoutMode(it) },
                onLeave = { store.leaveActiveCall() },
                onAttachVideoRenderer = { id, isScreen, renderer ->
                    store.attachCallVideoRenderer(id, isScreen, renderer)
                },
                onDetachVideoRenderer = { id, isScreen, renderer ->
                    store.detachCallVideoRenderer(id, isScreen, renderer)
                },
                onDetachAndReleaseVideoRenderer = { id, isScreen, renderer ->
                    store.detachAndReleaseCallVideoRenderer(id, isScreen, renderer)
                },
            )
        }

        // Incoming Call Ring Banner (always visible above chat / minimized call)
        uiState.incomingCall?.let { ring ->
            IncomingCallBanner(
                ring = ring,
                onAcceptAudio = {
                    requestCallPermissionsAndRun(withVideo = false) { _ ->
                        store.acceptIncomingCall(withVideo = false)
                    }
                },
                onAcceptVideo = {
                    requestCallPermissionsAndRun(withVideo = true) { effectiveVideo ->
                        store.acceptIncomingCall(withVideo = effectiveVideo)
                    }
                },
                onDecline = { store.declineIncomingCall() },
                modifier = Modifier.align(Alignment.TopCenter),
            )
        }

        // Floating Error / Permission Action Banner (visible above both chat & Call Stage, with 1-tap Open Settings)
        val bannerMessage = uiState.errorBanner
        if (!bannerMessage.isNullOrBlank()) {
            val bannerShape = RoundedCornerShape(ClarityRadius.r10.dp)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp)
                    .widthIn(max = 520.dp)
                    .fillMaxWidth()
                    .clip(bannerShape)
                    .background(colors.surfaceOverlay)
                    .border(1.dp, colors.danger.copy(alpha = 0.55f), bannerShape)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.StatusAlert,
                    size = 16.dp,
                    tint = colors.danger,
                )
                Text(
                    text = bannerMessage,
                    style = ClarityTheme.typography.caption,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                if (uiState.errorBannerOpenSettings) {
                    Text(
                        text = "Open Settings",
                        style = ClarityTheme.typography.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textOnAccent,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.accent)
                            .clickable {
                                store.dismissErrorBanner()
                                openAppSettings()
                            }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .clickable { store.dismissErrorBanner() }
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 14.dp,
                        tint = colors.textSecondary,
                    )
                }
            }
        }
    }
}

@Composable
private fun CompactBottomTabBar(
    selectedTab: MobileRootTab,
    showSpacesTab: Boolean,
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
            buildList {
                add(Triple(MobileRootTab.Chats, ClarityStrings.navChats, ClarityIcon.NavChats))
                if (showSpacesTab) {
                    add(Triple(MobileRootTab.Spaces, ClarityStrings.navSpaces, ClarityIcon.NavSpaces))
                }
                add(Triple(MobileRootTab.Activity, ClarityStrings.navActivity, ClarityIcon.NavActivity))
                add(Triple(MobileRootTab.Settings, ClarityStrings.navSettings, ClarityIcon.NavSettings))
            }.forEach { (tab, label, icon) ->
                val isSelected = selectedTab == tab
                val badge = when (tab) {
                    MobileRootTab.Chats -> chatsUnreadBadge
                    MobileRootTab.Spaces -> 0
                    MobileRootTab.Activity -> activityUnreadBadge
                    MobileRootTab.Settings -> 0
                }
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .semantics { selected = isSelected }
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
    onSelectSpaces: () -> Unit,
    onSelectPinnedSpace: (String) -> Unit,
    onSelectActivity: () -> Unit,
    onOpenSettings: () -> Unit,
    onOpenProfile: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .width(64.dp)
            .fillMaxHeight()
            .background(colors.surfaceRail)
            .padding(vertical = 14.dp),
    ) {
        AlkemioAppMark(size = 34.dp, cornerRadius = 9.dp)
        Spacer(Modifier.height(4.dp))

        RailIconButton(
            icon = ClarityIcon.NavChats,
            label = ClarityStrings.navChats,
            isSelected = uiState.tabletSection == TabletPrimarySection.Chats,
            badgeCount = uiState.effectiveBadgeCount.toInt(),
            onClick = onSelectChats,
        )

        val showSpaces = uiState.appPreferences.experimentalSpacesEnabled
        if (showSpaces) {
            RailIconButton(
                icon = ClarityIcon.NavSpaces,
                label = ClarityStrings.navSpaces,
                isSelected = uiState.tabletSection == TabletPrimarySection.Spaces && uiState.activeSpaceLensId == null,
                badgeCount = 0,
                onClick = onSelectSpaces,
            )
        }

        RailIconButton(
            icon = ClarityIcon.NavActivity,
            label = ClarityStrings.navActivity,
            isSelected = uiState.tabletSection == TabletPrimarySection.Activity,
            badgeCount = uiState.activityBadgeCount.toInt(),
            onClick = onSelectActivity,
        )

        // Pinned Spaces as fast local lens chips on Tablet rail (only when Experimental Spaces is enabled)
        val pinned = if (showSpaces) uiState.pinnedSpaces else emptyList()
        if (pinned.isNotEmpty()) {
            HorizontalDivider(
                color = colors.separator,
                modifier = Modifier.width(32.dp).padding(vertical = 2.dp),
            )
            pinned.take(5).forEach { space ->
                val isLensActive = uiState.showTabletSpaces && uiState.activeSpaceLensId == space.id
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                        .background(if (isLensActive) colors.surfaceSelected else Color.Transparent)
                        .border(
                            width = if (isLensActive) 1.5.dp else 0.dp,
                            color = if (isLensActive) colors.accent else Color.Transparent,
                            shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        )
                        .semantics {
                            contentDescription = space.displayName
                            selected = isLensActive
                        }
                        .clickable { onSelectPinnedSpace(space.id) },
                ) {
                    ClarityAvatar(
                        monogram = space.avatarMonogram,
                        colorIndex = space.avatarColorIndex,
                        size = 30.dp,
                        presenceBorderColor = colors.surfaceRail,
                    )
                }
            }
        }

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
            modifier = Modifier.clickable(onClick = onOpenProfile),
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
            .size(48.dp)
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(if (isSelected) colors.surfaceSelected else Color.Transparent)
            .semantics { selected = isSelected }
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
