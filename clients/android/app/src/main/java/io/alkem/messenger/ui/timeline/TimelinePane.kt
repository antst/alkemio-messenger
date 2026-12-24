package io.alkem.messenger.ui.timeline

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.ComposerMode
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.MediaTransferState
import io.alkem.messenger.core.StagedAttachment
import io.alkem.messenger.core.displayBodyPlain
import io.alkem.messenger.core.extractTrailingMentionQuery
import io.alkem.messenger.core.resolveDirectPeerPresence
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatDatePill
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.platform.AudioPlaybackManager
import io.alkem.messenger.platform.AudioPlaybackState
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.platform.PickedLocalFile
import io.alkem.messenger.platform.VoiceNoteRecorder
import io.alkem.messenger.ui.ClarityBreakpoint
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiMediaKind
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomMember
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSendState
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiUrlPreview
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * A contiguous sender turn in the Clarity "4 · 8 · 16" timeline stream.
 *
 * Splits cleanly at sender changes, day boundaries, AND unread divider boundaries.
 */
data class TimelineTurn(
    val id: String,
    val senderId: String,
    val isOwn: Boolean,
    val startsNewDay: Boolean,
    val startsUnreadDivider: Boolean = false,
    val items: List<FfiTimelineItem>,
)

fun groupTimelineIntoTurns(
    items: List<FfiTimelineItem>,
    myActorId: String?,
    fullyReadEventId: String? = null,
    fullyReadUpToTsMs: Long? = null,
): List<TimelineTurn> {
    if (items.isEmpty()) return emptyList()

    // Identify first unread peer message index for the "New messages" divider
    val firstUnreadIdx: Int = run {
        if (fullyReadEventId == null && fullyReadUpToTsMs == null) return@run -1
        val anchorIdx = if (fullyReadEventId != null) {
            items.indexOfFirst { it.id == fullyReadEventId || it.matrixEventId == fullyReadEventId }
        } else {
            -1
        }
        val candidateStart = if (anchorIdx >= 0) {
            anchorIdx + 1
        } else if (fullyReadUpToTsMs != null) {
            items.indexOfFirst { it.timestampMs > fullyReadUpToTsMs }
        } else {
            -1
        }
        if (candidateStart in items.indices) {
            // Only show unread divider if there is at least one peer message after the boundary
            val firstPeerIdx = (candidateStart until items.size).firstOrNull { idx ->
                myActorId == null || items[idx].senderId != myActorId
            }
            firstPeerIdx ?: -1
        } else {
            -1
        }
    }

    val turns = mutableListOf<TimelineTurn>()
    var currentItems = mutableListOf<FfiTimelineItem>()
    var currentSender: String? = null
    var currentDayStart = false
    var currentUnreadStart = false

    items.forEachIndexed { idx, item ->
        val isUnreadBoundary = idx == firstUnreadIdx
        val startsNewTurn = currentSender == null ||
            item.senderId != currentSender ||
            item.startsNewDayUtc ||
            isUnreadBoundary ||
            !item.isGroupedWithPrevious

        if (startsNewTurn && currentItems.isNotEmpty()) {
            val first = currentItems.first()
            turns.add(
                TimelineTurn(
                    id = first.id,
                    senderId = first.senderId,
                    isOwn = myActorId != null && first.senderId == myActorId,
                    startsNewDay = currentDayStart,
                    startsUnreadDivider = currentUnreadStart,
                    items = currentItems.toList(),
                ),
            )
            currentItems = mutableListOf()
        }

        if (currentItems.isEmpty()) {
            currentSender = item.senderId
            currentDayStart = item.startsNewDayUtc
            currentUnreadStart = isUnreadBoundary
        }
        currentItems.add(item)
    }

    if (currentItems.isNotEmpty()) {
        val first = currentItems.first()
        turns.add(
            TimelineTurn(
                id = first.id,
                senderId = first.senderId,
                isOwn = myActorId != null && first.senderId == myActorId,
                startsNewDay = currentDayStart,
                startsUnreadDivider = currentUnreadStart,
                items = currentItems.toList(),
            ),
        )
    }
    return turns
}

fun isMessageReadByPeer(room: FfiRoomSummary?, item: FfiTimelineItem): Boolean {
    if (room == null) return false
    if (item.sendState != FfiSendState.SENT) return false
    val peerReadId = room.peerReadEventId
    if (peerReadId != null && (peerReadId == item.matrixEventId || peerReadId == item.id)) {
        return true
    }
    val peerReadUpTo = room.peerReadUpToTsMs ?: return false
    return peerReadUpTo >= item.timestampMs
}

/**
 * Own sent text messages are editable (regardless of `localEchoId`); media messages are not.
 */
fun canEditTimelineMessage(item: FfiTimelineItem, isOwn: Boolean): Boolean =
    isOwn && !item.isRedacted && item.sendState == FfiSendState.SENT && item.mediaMxcUri == null

/**
 * Own sent messages (both text and media, regardless of `localEchoId`) are deletable.
 */
fun canDeleteTimelineMessage(item: FfiTimelineItem, isOwn: Boolean): Boolean =
    isOwn && !item.isRedacted && item.sendState == FfiSendState.SENT

/**
 * Pure scroll-pin decision ensuring initial gap-fill hydration (`turns.size` grows while
 * `newestItemId` stays unchanged) keeps the viewport pinned at the bottom when the user was
 * already at bottom, while preserving reading position whenever the user explicitly scrolled up.
 */
internal fun shouldAutoScrollTimelineToBottom(
    roomChanged: Boolean,
    ownMessageSent: Boolean,
    wasPinnedToBottom: Boolean,
    scrollToTopForPreview: Boolean,
    isJumpingToMessage: Boolean = false,
    hasJumpTarget: Boolean = false,
): Boolean = !scrollToTopForPreview &&
    !isJumpingToMessage &&
    !hasJumpTarget &&
    (roomChanged || ownMessageSent || wasPinnedToBottom)

internal const val TIMELINE_KEYBOARD_DISMISS_DISTANCE_DP = 64f
internal const val TIMELINE_KEYBOARD_DISMISS_VELOCITY_DP_PER_SEC = 600f

/**
 * Pure viewport-resize scroll planner for top-down (`reverseLayout = false`) chat timelines:
 * - When the viewport SHRINKS (`previousHeightPx > currentHeightPx`, e.g. IME keyboard opening or
 *   multiline composer / reply / attachments growing), returns positive `deltaPx` so `scrollBy(deltaPx)`
 *   shifts messages upward in lockstep — keeping the bottom-visible message right above the composer.
 * - When the viewport GROWS (`currentHeightPx > previousHeightPx`, e.g. keyboard closing), returns `0f`
 *   so scrolled-up reading position at the top of the screen never jumps (caller re-pins if pinned).
 * - Never interferes during active user scrolling or jump-to-message navigation.
 */
internal fun computeTimelineViewportResizeScrollDeltaPx(
    previousHeightPx: Int,
    currentHeightPx: Int,
    wasPinnedToBottom: Boolean,
    isUserScrolling: Boolean,
    isJumpingToMessage: Boolean,
): Float {
    if (previousHeightPx <= 0 || currentHeightPx <= 0) return 0f
    if (isUserScrolling || isJumpingToMessage) return 0f
    val deltaPx = previousHeightPx - currentHeightPx
    return if (deltaPx > 0) deltaPx.toFloat() else 0f
}

/**
 * Pure Telegram-style scroll-up keyboard dismiss predicate:
 * - In a top-down `LazyColumn(reverseLayout = false)`, dragging finger DOWN (scrolling UP into
 *   older messages) produces positive `available.y > 0` and positive `velocity.y > 0`.
 * - Dismisses once per gesture when upward travel >= `64 dp` OR fast upward fling >= `600 dp/s`.
 */
internal fun shouldDismissKeyboardOnUpwardScroll(
    accumulatedUpwardScrollPx: Float,
    flingVelocityDownwardPxPerSec: Float?,
    distanceThresholdPx: Float,
    velocityThresholdPxPerSec: Float,
    alreadyDismissedForGesture: Boolean,
): Boolean {
    if (alreadyDismissedForGesture) return false
    if (accumulatedUpwardScrollPx >= distanceThresholdPx) return true
    if (flingVelocityDownwardPxPerSec != null &&
        flingVelocityDownwardPxPerSec >= velocityThresholdPxPerSec
    ) {
        return true
    }
    return false
}

internal class TimelineUpwardScrollDismissState(
    private val distanceThresholdPx: Float,
    private val velocityThresholdPxPerSec: Float,
) {
    var accumulatedUpwardPx: Float = 0f
        private set
    var dismissedForGesture: Boolean = false
        private set

    fun onUserScrollDelta(availableY: Float): Boolean {
        if (availableY < 0f) {
            accumulatedUpwardPx = 0f
            return false
        }
        if (availableY > 0f) {
            accumulatedUpwardPx += availableY
            if (shouldDismissKeyboardOnUpwardScroll(
                    accumulatedUpwardScrollPx = accumulatedUpwardPx,
                    flingVelocityDownwardPxPerSec = null,
                    distanceThresholdPx = distanceThresholdPx,
                    velocityThresholdPxPerSec = velocityThresholdPxPerSec,
                    alreadyDismissedForGesture = dismissedForGesture,
                )
            ) {
                dismissedForGesture = true
                return true
            }
        }
        return false
    }

    fun onUserPreFling(velocityY: Float): Boolean {
        if (velocityY <= 0f) {
            accumulatedUpwardPx = 0f
            return false
        }
        if (shouldDismissKeyboardOnUpwardScroll(
                accumulatedUpwardScrollPx = accumulatedUpwardPx,
                flingVelocityDownwardPxPerSec = velocityY,
                distanceThresholdPx = distanceThresholdPx,
                velocityThresholdPxPerSec = velocityThresholdPxPerSec,
                alreadyDismissedForGesture = dismissedForGesture,
            )
        ) {
            dismissedForGesture = true
            return true
        }
        return false
    }

    fun resetGesture() {
        accumulatedUpwardPx = 0f
        dismissedForGesture = false
    }
}

private fun firstHttpUrlInItem(item: FfiTimelineItem): String? {
    val blocks = item.displayRichBlocks.ifEmpty { item.richBlocks }
    for (block in blocks) {
        val spans = when (block) {
            is FfiRichBlock.Paragraph -> block.spans
            is FfiRichBlock.Quote -> block.spans
            else -> emptyList()
        }
        for (span in spans) {
            val url = when (span) {
                is FfiInlineSpan.Link -> span.url
                is FfiInlineSpan.StyledLink -> span.url
                else -> null
            }
            if (!url.isNullOrBlank() && (url.startsWith("https://", true) || url.startsWith("http://", true))) {
                return url
            }
        }
    }
    return null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TimelinePane(
    uiState: AlkemioUiState,
    breakpoint: ClarityBreakpoint,
    onBack: (() -> Unit)?,
    onToggleInfo: () -> Unit,
    onToggleSearch: () -> Unit,
    canStartCall: Boolean = false,
    onStartVoiceCall: () -> Unit = {},
    onStartVideoCall: () -> Unit = {},
    onJoinActiveCall: () -> Unit = {},
    onComposerTextChanged: (String) -> Unit,
    onSendMessage: () -> Unit,
    onSetReplyTarget: (FfiTimelineItem?, String?) -> Unit,
    onStartEditingMessage: (FfiTimelineItem) -> Unit,
    onClearComposerMode: () -> Unit,
    onInsertMention: (actorId: String?, displayName: String) -> Unit,
    onStagePickedFile: (PickedLocalFile) -> Unit,
    onRemoveStagedAttachment: (String) -> Unit,
    onSetRecordingVoiceNote: (Boolean) -> Unit,
    onSendVoiceNote: (localPath: String, mimeType: String, sizeBytes: Long) -> Unit,
    onToggleReaction: (FfiTimelineItem, String) -> Unit,
    onOpenThread: (FfiTimelineItem) -> Unit,
    onOpenMediaLightbox: (FfiTimelineItem) -> Unit,
    onRequestMedia: (mxcUri: String, fullSize: Boolean, roomId: String) -> Unit,
    onCancelMediaTransfer: (String) -> Unit,
    onRequestUrlPreview: (String) -> Unit,
    onForwardMessage: (FfiTimelineItem) -> Unit,
    onRedactMessage: (FfiTimelineItem) -> Unit,
    onLoadMessageReaders: suspend (roomId: String, messageId: String) -> List<FfiMessageReader>,
    onLoadMessageReactions: suspend (roomId: String, messageId: String) -> List<FfiReactionSender>,
    onClearHighlightedMessage: () -> Unit,
    onTimelineAtBottomChanged: (roomId: String, atBottom: Boolean) -> Unit = { _, _ -> },
    onReportError: (String) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current

    val room = uiState.selectedRoom
    val myActorId = uiState.myProfile?.id
    val turns = remember(uiState.timeline, myActorId, room?.fullyReadEventId, room?.fullyReadUpToTsMs) {
        groupTimelineIntoTurns(
            items = uiState.timeline,
            myActorId = myActorId,
            fullyReadEventId = room?.fullyReadEventId,
            fullyReadUpToTsMs = room?.fullyReadUpToTsMs,
        )
    }
    val listState = rememberLazyListState()

    val audioPlayer = remember(uiState.selectedRoomId, context) { AudioPlaybackManager(scope, context) }
    val audioState by audioPlayer.state.collectAsState()
    val voiceRecorder = remember(context, uiState.selectedRoomId) { VoiceNoteRecorder(context) }
    var recordingRoomId by remember(uiState.selectedRoomId) { mutableStateOf<String?>(null) }

    DisposableEffect(uiState.selectedRoomId, audioPlayer, voiceRecorder) {
        onDispose {
            audioPlayer.stop()
            voiceRecorder.cancelRecording()
            recordingRoomId = null
        }
    }

    // Pause audio playback and cancel active voice-note recording when the app backgrounds (ON_STOP)
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, audioPlayer, voiceRecorder) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                audioPlayer.pause()
                if (recordingRoomId != null) {
                    voiceRecorder.cancelRecording()
                    recordingRoomId = null
                    onSetRecordingVoiceNote(false)
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }

    var longPressedItem by remember(uiState.initialLongPressItemId, uiState.selectedRoomId) {
        mutableStateOf(
            uiState.initialLongPressItemId?.let { targetId ->
                uiState.timeline.firstOrNull { it.id == targetId }
            },
        )
    }
    var confirmDeleteItem by remember(uiState.selectedRoomId) { mutableStateOf<FfiTimelineItem?>(null) }
    var seenByReaders by remember(uiState.selectedRoomId) { mutableStateOf<List<FfiMessageReader>?>(null) }
    var reactorsSheetList by remember(uiState.selectedRoomId) { mutableStateOf<List<FfiReactionSender>?>(null) }
    var emojiPickerTargetItem by remember(uiState.selectedRoomId) { mutableStateOf<FfiTimelineItem?>(null) }
    var showAttachPickerSheet by remember(uiState.selectedRoomId) { mutableStateOf(false) }
    var pendingAttachRoomId by rememberSaveable { mutableStateOf<String?>(null) }
    val latestSelectedRoomId by rememberUpdatedState(uiState.selectedRoomId)

    val visualMediaLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia(),
    ) { uris ->
        val targetRoomId = pendingAttachRoomId
        pendingAttachRoomId = null
        if (uris.isNotEmpty() && targetRoomId != null) {
            scope.launch {
                for (uri in uris) {
                    val picked = MediaFileHelper.copyUriToCache(context, uri) ?: continue
                    if (latestSelectedRoomId == targetRoomId) {
                        onStagePickedFile(picked)
                    } else {
                        MediaFileHelper.deleteTempUploadFileIfOwned(picked.file.absolutePath)
                    }
                }
            }
        }
    }

    val documentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        val targetRoomId = pendingAttachRoomId
        pendingAttachRoomId = null
        if (uri != null && targetRoomId != null) {
            scope.launch {
                val picked = MediaFileHelper.copyUriToCache(context, uri) ?: return@launch
                if (latestSelectedRoomId == targetRoomId) {
                    onStagePickedFile(picked)
                } else {
                    MediaFileHelper.deleteTempUploadFileIfOwned(picked.file.absolutePath)
                }
            }
        }
    }

    val micPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val activeRoomId = uiState.selectedRoomId
        if (granted && activeRoomId != null && voiceRecorder.startRecording()) {
            recordingRoomId = activeRoomId
            onSetRecordingVoiceNote(true)
        }
    }

    BackHandler(enabled = longPressedItem != null) {
        longPressedItem = null
    }

    val newestItemId = uiState.timeline.lastOrNull()?.id
    var lastScrolledRoomId by remember { mutableStateOf<String?>(null) }
    var lastHandledSendNonce by remember { mutableLongStateOf(uiState.ownSendNonce) }
    var wasPinnedToBottom by remember(uiState.selectedRoomId) { mutableStateOf(true) }
    var isProgrammaticScroll by remember(uiState.selectedRoomId) { mutableStateOf(false) }
    var timelineViewportHeightPx by remember { mutableIntStateOf(0) }
    var isComposerFocused by remember(uiState.selectedRoomId) { mutableStateOf(false) }
    val latestOnTimelineAtBottomChanged by rememberUpdatedState(onTimelineAtBottomChanged)

    val density = LocalDensity.current
    val focusManager = LocalFocusManager.current
    val keyboardController = LocalSoftwareKeyboardController.current
    val imeInsets = WindowInsets.ime
    val latestComposerFocused by rememberUpdatedState(isComposerFocused)

    val keyboardDismissState = remember(density) {
        TimelineUpwardScrollDismissState(
            distanceThresholdPx = with(density) { TIMELINE_KEYBOARD_DISMISS_DISTANCE_DP.dp.toPx() },
            velocityThresholdPxPerSec = with(density) { TIMELINE_KEYBOARD_DISMISS_VELOCITY_DP_PER_SEC.dp.toPx() },
        )
    }
    val keyboardDismissConnection = remember(keyboardDismissState, focusManager, keyboardController, imeInsets, density) {
        object : NestedScrollConnection {
            private fun isKeyboardOrComposerActive(): Boolean =
                imeInsets.getBottom(density) > 0 || latestComposerFocused

            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput &&
                    isKeyboardOrComposerActive() &&
                    keyboardDismissState.onUserScrollDelta(available.y)
                ) {
                    focusManager.clearFocus()
                    keyboardController?.hide()
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (isKeyboardOrComposerActive() &&
                    keyboardDismissState.onUserPreFling(available.y)
                ) {
                    focusManager.clearFocus()
                    keyboardController?.hide()
                }
                return Velocity.Zero
            }

            override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
                keyboardDismissState.resetGesture()
                return Velocity.Zero
            }
        }
    }

    // Jump to searched/replied message: immediately unpin from bottom while loading/jumping so
    // paginating older turns (which changes turns.size) never cancels the jump and pulls back to bottom!
    LaunchedEffect(uiState.jumpToMessageNonce, uiState.isJumpingToMessage, uiState.jumpToMessageId) {
        if (uiState.isJumpingToMessage || uiState.jumpToMessageId != null) {
            wasPinnedToBottom = false
        }
        if (uiState.isJumpingToMessage) return@LaunchedEffect
        val targetId = uiState.jumpToMessageId ?: uiState.highlightedMessageId ?: return@LaunchedEffect
        val turnIdx = turns.indexOfFirst { turn -> turn.items.any { it.id == targetId } }
        if (turnIdx >= 0) {
            wasPinnedToBottom = false
            listState.animateScrollToItem(turnIdx)
        }
        delay(2000L)
        onClearHighlightedMessage()
    }

    val isAtBottom by remember {
        derivedStateOf {
            val info = listState.layoutInfo
            val total = info.totalItemsCount
            if (total <= 1) {
                true
            } else {
                val lastVisible = info.visibleItemsInfo.lastOrNull()
                lastVisible == null || lastVisible.index >= total - 2
            }
        }
    }

    // Track user-initiated scroll changes so explicit scroll-up unpins from bottom while
    // IME viewport shrink & gap-fill hydration (which occur without user scroll) stay pinned.
    LaunchedEffect(listState, uiState.selectedRoomId) {
        snapshotFlow { listState.isScrollInProgress to isAtBottom }
            .collect { (scrolling, atBottom) ->
                if (!scrolling) {
                    keyboardDismissState.resetGesture()
                }
                if (!isProgrammaticScroll && (scrolling || atBottom)) {
                    wasPinnedToBottom = atBottom
                }
            }
    }

    // Shift timeline in lockstep whenever viewport height shrinks (keyboard expanding or composer growing)
    // and keep pinned cleanly at bottom when viewport grows back while pinned.
    // Uses sequential `snapshotFlow` seeded from current height so room switches never drop the first
    // IME animation step and rapid 120 Hz frames never cancel an in-flight `scrollBy`.
    val latestTurnsSize by rememberUpdatedState(turns.size)
    val latestIsJumping by rememberUpdatedState(uiState.isJumpingToMessage || uiState.jumpToMessageId != null)
    LaunchedEffect(uiState.selectedRoomId) {
        var lastHeight = timelineViewportHeightPx
        snapshotFlow { timelineViewportHeightPx }.collect { cur ->
            val prev = lastHeight
            lastHeight = cur
            if (latestTurnsSize == 0 || prev <= 0 || cur <= 0 || prev == cur) return@collect
            val isJumping = latestIsJumping
            val isUserScrolling = listState.isScrollInProgress && !isProgrammaticScroll
            val deltaPx = computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = prev,
                currentHeightPx = cur,
                wasPinnedToBottom = wasPinnedToBottom,
                isUserScrolling = isUserScrolling,
                isJumpingToMessage = isJumping,
            )
            if (deltaPx > 0f) {
                isProgrammaticScroll = true
                try {
                    listState.scrollBy(deltaPx)
                    if (wasPinnedToBottom && !isAtBottom) {
                        listState.scrollToItem(latestTurnsSize)
                    }
                } finally {
                    isProgrammaticScroll = false
                }
            } else if (cur > prev && wasPinnedToBottom && !isUserScrolling && !isJumping && !isAtBottom) {
                isProgrammaticScroll = true
                try {
                    listState.scrollToItem(latestTurnsSize)
                } finally {
                    isProgrammaticScroll = false
                }
            }
        }
    }

    LaunchedEffect(uiState.selectedRoomId, isAtBottom) {
        val rid = uiState.selectedRoomId ?: return@LaunchedEffect
        latestOnTimelineAtBottomChanged(rid, isAtBottom)
    }

    // Reset bottom visibility when TimelinePane leaves composition (e.g. Activity Feed, Settings, Call Stage)
    DisposableEffect(uiState.selectedRoomId) {
        val rid = uiState.selectedRoomId
        onDispose {
            if (rid != null) {
                latestOnTimelineAtBottomChanged(rid, false)
            }
        }
    }

    // Include `turns.size` in keys so gap-fill hydration (where `newestItemId` stays unchanged
    // while missing middle messages M61..M79 hydrate) re-pins cleanly to the bottom!
    LaunchedEffect(
        uiState.selectedRoomId,
        newestItemId,
        turns.size,
        uiState.ownSendNonce,
        uiState.scrollToTopForPreview,
        uiState.isJumpingToMessage,
        uiState.jumpToMessageId,
    ) {
        if (turns.isEmpty()) return@LaunchedEffect
        if (uiState.scrollToTopForPreview) {
            listState.scrollToItem(0)
            wasPinnedToBottom = false
            lastScrolledRoomId = uiState.selectedRoomId
            lastHandledSendNonce = uiState.ownSendNonce
            return@LaunchedEffect
        }
        val roomChanged = lastScrolledRoomId != uiState.selectedRoomId
        val ownMessageSent = lastHandledSendNonce != uiState.ownSendNonce

        if (shouldAutoScrollTimelineToBottom(
                roomChanged = roomChanged,
                ownMessageSent = ownMessageSent,
                wasPinnedToBottom = wasPinnedToBottom,
                scrollToTopForPreview = false,
                isJumpingToMessage = uiState.isJumpingToMessage,
                hasJumpTarget = uiState.jumpToMessageId != null,
            )
        ) {
            isProgrammaticScroll = true
            try {
                listState.scrollToItem(turns.size)
                wasPinnedToBottom = true
            } finally {
                isProgrammaticScroll = false
            }
        }
        lastScrolledRoomId = uiState.selectedRoomId
        lastHandledSendNonce = uiState.ownSendNonce
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        if (room == null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.fillMaxSize(),
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.NavChats,
                        size = 32.dp,
                        tint = colors.textTertiary,
                    )
                    Text(
                        text = ClarityStrings.timelineSayHello,
                        style = type.bodySmall,
                        color = colors.textSecondary,
                    )
                }
            }
        } else {
            val insetsModifier = if (breakpoint.isCompact) {
                Modifier.windowInsetsPadding(WindowInsets.navigationBars.union(WindowInsets.ime))
            } else {
                Modifier.imePadding()
            }
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .then(insetsModifier),
            ) {
                val headerPeerPresence = resolveDirectPeerPresence(room, uiState.actorPresenceById)
                TimelineHeader(
                    room = room,
                    avatarPath = room.avatarMxc?.let { uiState.mediaPathCache[it] },
                    peerPresence = headerPeerPresence,
                    isCompact = breakpoint.isCompact,
                    showBackButton = onBack != null,
                    isInfoOpen = uiState.inspectorMode is InspectorMode.RoomInfo,
                    isSearchOpen = uiState.inspectorMode is InspectorMode.Search,
                    canStartCall = canStartCall,
                    onBack = onBack,
                    onStartVoiceCall = onStartVoiceCall,
                    onStartVideoCall = onStartVideoCall,
                    onToggleInfo = onToggleInfo,
                    onToggleSearch = onToggleSearch,
                )

                val roomHasOngoingCall = (!room.activeCallId.isNullOrBlank() || room.activeCallParticipants.isNotEmpty()) &&
                    uiState.activeCall?.roomId != room.id &&
                    canStartCall
                if (roomHasOngoingCall) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(colors.surfaceSelected)
                            .clickable(onClick = onJoinActiveCall)
                            .padding(horizontal = ClaritySpace.s16.dp, vertical = 9.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.CallPhone, size = 16.dp, tint = colors.accent)
                        Text(
                            text = "Call in progress",
                            style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            text = ClarityStrings.callsAccept,
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textOnAccent,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.accent)
                                .padding(horizontal = 12.dp, vertical = 4.dp),
                        )
                    }
                }

                HorizontalDivider(color = colors.separator)

                if (turns.isEmpty()) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(ClaritySpace.s24.dp),
                    ) {
                        Text(
                            text = ClarityStrings.timelineSayHello,
                            style = type.bodySmall,
                            color = colors.textSecondary,
                        )
                    }
                } else {
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .onSizeChanged { timelineViewportHeightPx = it.height },
                    ) {
                        LazyColumn(
                            state = listState,
                            contentPadding = PaddingValues(vertical = ClaritySpace.s16.dp),
                            verticalArrangement = Arrangement.spacedBy(breakpoint.timelineTurnGap),
                            modifier = Modifier
                                .fillMaxSize()
                                .nestedScroll(keyboardDismissConnection)
                                .semantics { contentDescription = ClarityStrings.a11yMessageTimeline },
                        ) {
                            items(items = turns, key = { it.id }) { turn ->
                                TimelineTurnBlock(
                                    turn = turn,
                                    room = room,
                                    breakpoint = breakpoint,
                                    highlightedMessageId = uiState.highlightedMessageId,
                                    actorPresenceById = uiState.actorPresenceById,
                                    mediaPathCache = uiState.mediaPathCache,
                                    mediaTransfers = uiState.mediaTransfers,
                                    urlPreviews = uiState.urlPreviews,
                                    showLinkPreviews = uiState.appPreferences.showLinkPreviews,
                                    audioState = audioState,
                                    onSwipeReply = { item -> onSetReplyTarget(item, null) },
                                    onLongPress = { item -> longPressedItem = item },
                                    onReactionClick = { item, emoji -> onToggleReaction(item, emoji) },
                                    onOpenReactors = { item ->
                                        scope.launch {
                                            reactorsSheetList = onLoadMessageReactions(item.roomId, item.id)
                                        }
                                    },
                                    onOpenThread = onOpenThread,
                                    onOpenMediaLightbox = onOpenMediaLightbox,
                                    onRequestMedia = onRequestMedia,
                                    onCancelMediaTransfer = onCancelMediaTransfer,
                                    onRequestUrlPreview = onRequestUrlPreview,
                                    onToggleAudioPlay = { item, path ->
                                        audioPlayer.togglePlay(
                                            itemId = item.id,
                                            localPath = path.orEmpty(),
                                            fallbackDurationMs = item.mediaDurationMs?.toLong() ?: 15_000L,
                                            allowSyntheticDemoFallback = uiState.isDemoMode,
                                            onError = onReportError,
                                        )
                                    },
                                    onSeekAudio = { itemId, frac -> audioPlayer.seekTo(itemId, frac) },
                                    onCycleAudioSpeed = { audioPlayer.cycleSpeed() },
                                    onCopyMessage = { item -> clipboard.setText(AnnotatedString(item.bodyPlain)) },
                                )
                            }
                            item(key = "timeline-bottom-anchor") {
                                Spacer(Modifier.height(0.dp))
                            }
                        }

                        if (!isAtBottom && !wasPinnedToBottom && !uiState.scrollToTopForPreview) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .align(Alignment.BottomEnd)
                                    .padding(ClaritySpace.s16.dp)
                                    .size(40.dp)
                                    .shadow(4.dp, CircleShape)
                                    .clip(CircleShape)
                                    .background(colors.surfaceOverlay)
                                    .border(1.dp, colors.separator, CircleShape)
                                    .clickable {
                                        wasPinnedToBottom = true
                                        scope.launch {
                                            listState.animateScrollToItem(turns.size)
                                        }
                                    }
                                    .semantics { contentDescription = "Jump to latest messages" },
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.ActionChevronDown,
                                    size = 20.dp,
                                    tint = colors.textPrimary,
                                )
                            }
                        }
                    }
                }

                HorizontalDivider(color = colors.separator)

                ComposerBar(
                    roomTitle = room.title,
                    text = uiState.composerText,
                    composerMode = uiState.composerMode,
                    stagedAttachments = uiState.stagedAttachments,
                    roomMembers = uiState.roomMembers,
                    isRecordingVoiceNote = uiState.isRecordingVoiceNote,
                    onTextChanged = onComposerTextChanged,
                    onComposerFocusChanged = { isComposerFocused = it },
                    onClearMode = onClearComposerMode,
                    onInsertMention = onInsertMention,
                    onRemoveAttachment = onRemoveStagedAttachment,
                    onOpenAttachPicker = { showAttachPickerSheet = true },
                    onStartVoiceRecord = {
                        val activeRoomId = uiState.selectedRoomId
                        val granted = ContextCompat.checkSelfPermission(
                            context,
                            Manifest.permission.RECORD_AUDIO,
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            if (activeRoomId != null && voiceRecorder.startRecording()) {
                                recordingRoomId = activeRoomId
                                onSetRecordingVoiceNote(true)
                            }
                        } else {
                            micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    },
                    onCancelVoiceRecord = {
                        voiceRecorder.cancelRecording()
                        recordingRoomId = null
                        onSetRecordingVoiceNote(false)
                    },
                    onFinishVoiceRecord = {
                        val expectedRoom = recordingRoomId
                        recordingRoomId = null
                        val recorded = voiceRecorder.stopRecording()
                        if (recorded != null && expectedRoom != null && expectedRoom == uiState.selectedRoomId) {
                            onSendVoiceNote(
                                recorded.file.absolutePath,
                                recorded.mimeType,
                                recorded.file.length(),
                            )
                        } else {
                            recorded?.file?.delete()
                            onSetRecordingVoiceNote(false)
                        }
                    },
                    onSend = onSendMessage,
                )
            }

            // Telegram-style lifted long-press overlay scoped strictly inside timeline column
            longPressedItem?.let { target ->
                val isOwn = myActorId != null && target.senderId == myActorId
                val isGroup = room.kind == FfiRoomKind.GROUP
                TelegramLongPressOverlay(
                    item = target,
                    isOwn = isOwn,
                    isGroup = isGroup,
                    quickReactions = uiState.topReactionEmojis,
                    onDismiss = { longPressedItem = null },
                    onReact = { emoji ->
                        longPressedItem = null
                        onToggleReaction(target, emoji)
                    },
                    onOpenEmojiPicker = {
                        val t = target
                        longPressedItem = null
                        emojiPickerTargetItem = t
                    },
                    onReply = {
                        longPressedItem = null
                        onSetReplyTarget(target, null)
                    },
                    onQuote = {
                        longPressedItem = null
                        onSetReplyTarget(target, target.bodyPlain.take(180))
                    },
                    onReplyInThread = {
                        longPressedItem = null
                        onOpenThread(target)
                    },
                    onEdit = {
                        longPressedItem = null
                        onStartEditingMessage(target)
                    },
                    onForward = {
                        longPressedItem = null
                        onForwardMessage(target)
                    },
                    onCopy = {
                        clipboard.setText(AnnotatedString(target.bodyPlain))
                        longPressedItem = null
                    },
                    onSeenBy = {
                        longPressedItem = null
                        scope.launch {
                            seenByReaders = onLoadMessageReaders(target.roomId, target.id)
                        }
                    },
                    onDelete = {
                        longPressedItem = null
                        confirmDeleteItem = target
                    },
                )
            }
        }
    }

    if (showAttachPickerSheet) {
        ModalBottomSheet(
            onDismissRequest = { showAttachPickerSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s20.dp)
                    .padding(bottom = ClaritySpace.s24.dp),
            ) {
                Text(text = ClarityStrings.a11yAttachFile, style = type.title, color = colors.textPrimary)
                Spacer(Modifier.height(12.dp))
                OverlayActionRow(
                    icon = ClarityIcon.ComposerImage,
                    label = ClarityStrings.composerAttachPhotoVideo,
                ) {
                    showAttachPickerSheet = false
                    pendingAttachRoomId = uiState.selectedRoomId
                    visualMediaLauncher.launch(
                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo),
                    )
                }
                HorizontalDivider(color = colors.separator)
                OverlayActionRow(
                    icon = ClarityIcon.ComposerFile,
                    label = ClarityStrings.composerAttachFile,
                ) {
                    showAttachPickerSheet = false
                    pendingAttachRoomId = uiState.selectedRoomId
                    documentLauncher.launch(arrayOf("*/*"))
                }
            }
        }
    }

    emojiPickerTargetItem?.let { target ->
        EmojiPickerBottomSheet(
            onPick = { emoji ->
                emojiPickerTargetItem = null
                onToggleReaction(target, emoji)
            },
            onDismiss = { emojiPickerTargetItem = null },
        )
    }

    reactorsSheetList?.let { reactors ->
        ReactorsBottomSheet(
            reactors = reactors,
            mediaPathCache = uiState.mediaPathCache,
            onDismiss = { reactorsSheetList = null },
        )
    }

    seenByReaders?.let { readers ->
        ModalBottomSheet(
            onDismissRequest = { seenByReaders = null },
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
                    text = ClarityStrings.timelineReadByTitle.replace("{count}", readers.size.toString()),
                    style = type.title,
                    color = colors.textPrimary,
                )
                Spacer(Modifier.height(ClaritySpace.s12.dp))
                if (readers.isEmpty()) {
                    Text(
                        text = ClarityStrings.timelineReadByEmpty,
                        style = type.bodySmall,
                        color = colors.textSecondary,
                        modifier = Modifier.padding(vertical = 12.dp),
                    )
                } else {
                    readers.forEach { reader ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 8.dp),
                        ) {
                            ClarityAvatar(
                                monogram = reader.avatarMonogram,
                                colorIndex = reader.avatarColorIndex,
                                size = 34.dp,
                                localImagePath = reader.avatarMxc?.let { uiState.mediaPathCache[it] },
                                presenceBorderColor = colors.surfaceOverlay,
                            )
                            Text(
                                text = reader.displayName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson,
                                style = type.body,
                                color = colors.textPrimary,
                                modifier = Modifier.weight(1f),
                            )
                            reader.readAtMs?.let { readAt ->
                                Text(
                                    text = formatMessageTime(readAt),
                                    style = type.caption,
                                    color = colors.textSecondary,
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    confirmDeleteItem?.let { target ->
        AlertDialog(
            onDismissRequest = { confirmDeleteItem = null },
            containerColor = colors.surfaceOverlay,
            title = {
                Text(
                    text = ClarityStrings.timelineDeleteMessage,
                    style = type.title,
                    color = colors.textPrimary,
                )
            },
            text = {
                Text(
                    text = "This removes the message for everyone in the chat.",
                    style = type.bodySmall,
                    color = colors.textSecondary,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmDeleteItem = null
                        onRedactMessage(target)
                    },
                ) {
                    Text(
                        text = ClarityStrings.timelineDeleteMessage,
                        color = colors.danger,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmDeleteItem = null }) {
                    Text(text = ClarityStrings.signinCancel, color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun TimelineHeader(
    room: FfiRoomSummary,
    avatarPath: String?,
    peerPresence: FfiPresenceState?,
    isCompact: Boolean,
    showBackButton: Boolean,
    isInfoOpen: Boolean,
    isSearchOpen: Boolean,
    canStartCall: Boolean,
    onBack: (() -> Unit)?,
    onStartVoiceCall: () -> Unit,
    onStartVideoCall: () -> Unit,
    onToggleInfo: () -> Unit,
    onToggleSearch: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var showOverflowMenu by remember(room.id) { mutableStateOf(false) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .fillMaxWidth()
            .height(56.dp)
            .background(colors.surfaceCanvas)
            .padding(horizontal = 8.dp),
    ) {
        if (showBackButton && onBack != null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onBack),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronLeft,
                    size = 20.dp,
                    tint = colors.accent,
                    contentDescription = "Back",
                )
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .weight(1f)
                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                .clickable(onClick = onToggleInfo)
                .padding(vertical = 4.dp, horizontal = 4.dp),
        ) {
            ClarityAvatar(
                monogram = room.avatarMonogram,
                colorIndex = room.avatarColorIndex,
                size = 34.dp,
                localImagePath = avatarPath,
                presence = peerPresence,
                presenceBorderColor = colors.surfaceCanvas,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = room.title,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = when {
                    room.typingNames.isNotEmpty() -> "${room.typingNames.first()} is ${ClarityStrings.chatlistTyping}"
                    room.kind == FfiRoomKind.GROUP -> room.topic?.takeIf { it.isNotBlank() } ?: ClarityStrings.inspectorGroupInfo
                    else -> ClarityStrings.inspectorContactInfo
                }
                Text(
                    text = subtitle,
                    style = type.caption,
                    color = if (room.typingNames.isNotEmpty()) colors.accent else colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        if (isCompact) {
            // Compact phone (< 600 dp): 2 clean 48 dp header buttons (Call + Overflow) so the
            // chat title keeps full breathing room while all actions remain one tap away.
            if (canStartCall) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onStartVoiceCall)
                        .semantics { contentDescription = ClarityStrings.a11yStartVoiceCall },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallPhone,
                        size = 19.dp,
                        tint = colors.textSecondary,
                    )
                }
            }
            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .background(if (isInfoOpen || isSearchOpen) colors.surfaceSelected else Color.Transparent)
                        .clickable { showOverflowMenu = true }
                        .semantics { contentDescription = ClarityStrings.a11yToggleInspector },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionMore,
                        size = 19.dp,
                        tint = if (isInfoOpen || isSearchOpen) colors.accent else colors.textSecondary,
                    )
                }
                DropdownMenu(
                    expanded = showOverflowMenu,
                    onDismissRequest = { showOverflowMenu = false },
                    containerColor = colors.surfaceOverlay,
                ) {
                    if (canStartCall) {
                        DropdownMenuItem(
                            text = { Text(ClarityStrings.a11yStartVideoCall, style = type.bodySmall, color = colors.textPrimary) },
                            leadingIcon = { ClarityIconView(icon = ClarityIcon.CallVideo, size = 18.dp, tint = colors.textSecondary) },
                            onClick = {
                                showOverflowMenu = false
                                onStartVideoCall()
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.headerSearchInChat, style = type.bodySmall, color = colors.textPrimary) },
                        leadingIcon = { ClarityIconView(icon = ClarityIcon.ActionSearch, size = 18.dp, tint = colors.textSecondary) },
                        onClick = {
                            showOverflowMenu = false
                            onToggleSearch()
                        },
                    )
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = if (room.kind == FfiRoomKind.GROUP) ClarityStrings.inspectorGroupInfo else ClarityStrings.inspectorContactInfo,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                        },
                        leadingIcon = { ClarityIconView(icon = ClarityIcon.MessageInfo, size = 18.dp, tint = colors.textSecondary) },
                        onClick = {
                            showOverflowMenu = false
                            onToggleInfo()
                        },
                    )
                }
            }
        } else {
            // Medium & Wide Tablet: all 4 header actions side-by-side
            if (canStartCall) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onStartVoiceCall)
                        .semantics { contentDescription = ClarityStrings.a11yStartVoiceCall },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallPhone,
                        size = 18.dp,
                        tint = colors.textSecondary,
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onStartVideoCall)
                        .semantics { contentDescription = ClarityStrings.a11yStartVideoCall },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.CallVideo,
                        size = 18.dp,
                        tint = colors.textSecondary,
                    )
                }
            }

            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(44.dp)
                    .clip(CircleShape)
                    .background(if (isSearchOpen) colors.surfaceSelected else Color.Transparent)
                    .clickable(onClick = onToggleSearch)
                    .semantics { contentDescription = ClarityStrings.a11ySearchInChat },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionSearch,
                    size = 18.dp,
                    tint = if (isSearchOpen) colors.accent else colors.textSecondary,
                )
            }

            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(44.dp)
                    .clip(CircleShape)
                    .background(if (isInfoOpen) colors.surfaceSelected else Color.Transparent)
                    .clickable(onClick = onToggleInfo)
                    .semantics { contentDescription = ClarityStrings.a11yToggleInspector },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.MessageInfo,
                    size = 19.dp,
                    tint = if (isInfoOpen) colors.accent else colors.textSecondary,
                )
            }
        }
    }
}

@Composable
private fun TimelineTurnBlock(
    turn: TimelineTurn,
    room: FfiRoomSummary,
    breakpoint: ClarityBreakpoint,
    highlightedMessageId: String?,
    actorPresenceById: Map<String, FfiPresenceState>,
    mediaPathCache: Map<String, String>,
    mediaTransfers: Map<String, MediaTransferState>,
    urlPreviews: Map<String, FfiUrlPreview>,
    showLinkPreviews: Boolean,
    audioState: AudioPlaybackState,
    onSwipeReply: (FfiTimelineItem) -> Unit,
    onLongPress: (FfiTimelineItem) -> Unit,
    onReactionClick: (FfiTimelineItem, String) -> Unit,
    onOpenReactors: (FfiTimelineItem) -> Unit,
    onOpenThread: (FfiTimelineItem) -> Unit,
    onOpenMediaLightbox: (FfiTimelineItem) -> Unit,
    onRequestMedia: (mxcUri: String, fullSize: Boolean, roomId: String) -> Unit,
    onCancelMediaTransfer: (String) -> Unit,
    onRequestUrlPreview: (String) -> Unit,
    onToggleAudioPlay: (FfiTimelineItem, String?) -> Unit,
    onSeekAudio: (String, Float) -> Unit,
    onCycleAudioSpeed: () -> Unit,
    onCopyMessage: (FfiTimelineItem) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val first = turn.items.first()
    val outerGutter = ClarityLayout.timelineHorizontalPadding.dp
    val ownBleed = ClarityLayout.timelineOwnPanelBleed.dp

    Column(
        verticalArrangement = Arrangement.spacedBy(breakpoint.timelineTurnGap),
        modifier = Modifier.fillMaxWidth(),
    ) {
        if (turn.startsNewDay) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = outerGutter),
            ) {
                Text(
                    text = formatDatePill(first.timestampMs),
                    style = type.caption,
                    color = colors.textSecondary,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceRaised)
                        .border(0.5.dp, colors.separator, CircleShape)
                        .padding(horizontal = 12.dp, vertical = 4.dp),
                )
            }
        }

        if (turn.startsUnreadDivider) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = outerGutter),
            ) {
                HorizontalDivider(color = colors.accent.copy(alpha = 0.45f), modifier = Modifier.weight(1f))
                Text(
                    text = ClarityStrings.timelineNewMessages,
                    style = type.badge,
                    color = colors.accent,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceSelected)
                        .padding(horizontal = 10.dp, vertical = 3.dp),
                )
                HorizontalDivider(color = colors.accent.copy(alpha = 0.45f), modifier = Modifier.weight(1f))
            }
        }

        val panelShape = RoundedCornerShape(ClarityRadius.r10.dp)
        val panelModifier = if (turn.isOwn) {
            Modifier
                .fillMaxWidth()
                .padding(horizontal = (outerGutter - ownBleed).coerceAtLeast(0.dp))
                .clip(panelShape)
                .background(colors.surfaceOwn)
                .then(
                    if (colors.isHighContrast) {
                        Modifier.border(1.dp, colors.separator, panelShape)
                    } else {
                        Modifier
                    },
                )
                .padding(
                    horizontal = ownBleed,
                    vertical = breakpoint.timelineOwnPanelPadding,
                )
        } else {
            Modifier
                .fillMaxWidth()
                .padding(horizontal = outerGutter)
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(breakpoint.timelineBurstGap),
            modifier = panelModifier,
        ) {
            // Side-by-side 36 dp avatar + [SenderName + Timestamp directly above 1st message]
            // (matches Apple & Qt's ~20 dp name-to-body baseline pitch)
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                val senderPresence = if (room.kind == FfiRoomKind.GROUP &&
                    !turn.isOwn &&
                    !first.senderIsVirtualContributor
                ) {
                    actorPresenceById[first.senderId]
                } else {
                    null
                }
                ClarityAvatar(
                    monogram = first.senderAvatarMonogram,
                    colorIndex = first.senderAvatarColorIndex,
                    size = 36.dp,
                    localImagePath = first.senderAvatarMxc?.let { mediaPathCache[it] },
                    presence = senderPresence,
                    presenceBorderColor = if (turn.isOwn) colors.surfaceOwn else colors.surfaceCanvas,
                )
                Column(
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = first.senderName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson,
                            style = type.rowTitle,
                            color = if (turn.isOwn) colors.accent else colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        Text(
                            text = formatMessageTime(first.timestampMs),
                            style = type.caption,
                            color = colors.textSecondary,
                        )
                    }
                    val firstTransfer = first.mediaMxcUri?.let { mxc ->
                        mediaTransfers.values.firstOrNull { it.mxcUri == mxc }
                    }
                    TimelineMessageRow(
                        item = first,
                        room = room,
                        isOwn = turn.isOwn,
                        isBurstEnd = turn.items.size == 1,
                        isHighlighted = highlightedMessageId == first.id,
                        leadingStartPadding = 0.dp,
                        localMediaPath = first.mediaMxcUri?.let { mediaPathCache[it] },
                        mediaTransfer = firstTransfer,
                        urlPreviews = urlPreviews,
                        showLinkPreviews = showLinkPreviews,
                        audioState = audioState,
                        onSwipeReply = { onSwipeReply(first) },
                        onLongPress = { onLongPress(first) },
                        onReactionClick = { emoji -> onReactionClick(first, emoji) },
                        onOpenReactors = { onOpenReactors(first) },
                        onOpenThread = { onOpenThread(first) },
                        onOpenMediaLightbox = { onOpenMediaLightbox(first) },
                        onRequestMedia = { full ->
                            first.mediaMxcUri?.let { onRequestMedia(it, full, first.roomId) }
                        },
                        onCancelMediaTransfer = onCancelMediaTransfer,
                        onRequestUrlPreview = onRequestUrlPreview,
                        onToggleAudioPlay = { onToggleAudioPlay(first, first.mediaMxcUri?.let { mediaPathCache[it] }) },
                        onSeekAudio = { frac -> onSeekAudio(first.id, frac) },
                        onCycleAudioSpeed = onCycleAudioSpeed,
                        onCopyMessage = { onCopyMessage(first) },
                    )
                }
            }

            turn.items.drop(1).forEachIndexed { tailIdx, item ->
                val isBurstEnd = tailIdx == turn.items.lastIndex - 1
                val transfer = item.mediaMxcUri?.let { mxc ->
                    mediaTransfers.values.firstOrNull { it.mxcUri == mxc }
                }
                TimelineMessageRow(
                    item = item,
                    room = room,
                    isOwn = turn.isOwn,
                    isBurstEnd = isBurstEnd,
                    isHighlighted = highlightedMessageId == item.id,
                    leadingStartPadding = 46.dp,
                    localMediaPath = item.mediaMxcUri?.let { mediaPathCache[it] },
                    mediaTransfer = transfer,
                    urlPreviews = urlPreviews,
                    showLinkPreviews = showLinkPreviews,
                    audioState = audioState,
                    onSwipeReply = { onSwipeReply(item) },
                    onLongPress = { onLongPress(item) },
                    onReactionClick = { emoji -> onReactionClick(item, emoji) },
                    onOpenReactors = { onOpenReactors(item) },
                    onOpenThread = { onOpenThread(item) },
                    onOpenMediaLightbox = { onOpenMediaLightbox(item) },
                    onRequestMedia = { full ->
                        item.mediaMxcUri?.let { onRequestMedia(it, full, item.roomId) }
                    },
                    onCancelMediaTransfer = onCancelMediaTransfer,
                    onRequestUrlPreview = onRequestUrlPreview,
                    onToggleAudioPlay = { onToggleAudioPlay(item, item.mediaMxcUri?.let { mediaPathCache[it] }) },
                    onSeekAudio = { frac -> onSeekAudio(item.id, frac) },
                    onCycleAudioSpeed = onCycleAudioSpeed,
                    onCopyMessage = { onCopyMessage(item) },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
private fun TimelineMessageRow(
    item: FfiTimelineItem,
    room: FfiRoomSummary,
    isOwn: Boolean,
    isBurstEnd: Boolean,
    isHighlighted: Boolean,
    leadingStartPadding: Dp,
    localMediaPath: String?,
    mediaTransfer: MediaTransferState?,
    urlPreviews: Map<String, FfiUrlPreview>,
    showLinkPreviews: Boolean,
    audioState: AudioPlaybackState,
    onSwipeReply: () -> Unit,
    onLongPress: () -> Unit,
    onReactionClick: (String) -> Unit,
    onOpenReactors: () -> Unit,
    onOpenThread: () -> Unit,
    onOpenMediaLightbox: () -> Unit,
    onRequestMedia: (Boolean) -> Unit,
    onCancelMediaTransfer: (String) -> Unit,
    onRequestUrlPreview: (String) -> Unit,
    onToggleAudioPlay: () -> Unit,
    onSeekAudio: (Float) -> Unit,
    onCycleAudioSpeed: () -> Unit,
    onCopyMessage: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val haptic = LocalHapticFeedback.current
    val gestureScope = rememberCoroutineScope()
    val touchSlopPx = LocalViewConfiguration.current.touchSlop
    val density = LocalDensity.current
    val swipeTriggerPx = remember(density) { with(density) { 56.dp.toPx() } }
    val swipeMaxDragPx = remember(density) { with(density) { 96.dp.toPx() } }
    val currentOnSwipeReply by rememberUpdatedState(onSwipeReply)
    val currentOnLongPress by rememberUpdatedState(onLongPress)

    var isPressedForLongPress by remember { mutableStateOf(false) }
    var swipeOffsetPx by remember { mutableFloatStateOf(0f) }

    val pressScale by animateFloatAsState(
        targetValue = if (isPressedForLongPress) 0.975f else 1f,
        animationSpec = tween(durationMillis = 160),
        label = "messagePressScale",
    )
    val rowBg by animateColorAsState(
        targetValue = when {
            isHighlighted -> colors.surfaceSelected
            isPressedForLongPress -> colors.surfacePressed
            else -> Color.Transparent
        },
        animationSpec = tween(durationMillis = 220),
        label = "messageHighlightBg",
    )

    val firstUrl = remember(item.id, item.bodyPlain) { firstHttpUrlInItem(item) }
    LaunchedEffect(firstUrl, showLinkPreviews) {
        if (showLinkPreviews && firstUrl != null) {
            onRequestUrlPreview(firstUrl)
        }
    }

    val bringIntoViewRequester = remember { BringIntoViewRequester() }
    LaunchedEffect(isHighlighted) {
        if (isHighlighted) {
            delay(60L)
            runCatching { bringIntoViewRequester.bringIntoView() }
        }
    }

    val rowModifier = Modifier
        .fillMaxWidth()
        .padding(start = leadingStartPadding)
        .bringIntoViewRequester(bringIntoViewRequester)
        .offset { IntOffset(swipeOffsetPx.roundToInt(), 0) }
        .scale(pressScale)
        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
        .background(rowBg)
        .semantics {
            customActions = listOf(
                CustomAccessibilityAction(ClarityStrings.timelineReply) {
                    currentOnSwipeReply()
                    true
                },
                CustomAccessibilityAction(ClarityStrings.timelineCopyMessage) {
                    onCopyMessage()
                    true
                },
                CustomAccessibilityAction(ClarityStrings.timelineMoreActions) {
                    currentOnLongPress()
                    true
                },
            )
        }
        .pointerInput(item.id) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false)
                var totalDx = 0f
                var totalDy = 0f
                var horizontalLocked = false
                var longPressTriggered = false

                val longPressJob = gestureScope.launch {
                    delay(80L)
                    isPressedForLongPress = true
                    delay(160L)
                    longPressTriggered = true
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    currentOnLongPress()
                }

                try {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Main)
                        val change = event.changes.firstOrNull { it.id == down.id } ?: break
                        if (!change.pressed) break
                        val delta = change.positionChange()
                        totalDx += delta.x
                        totalDy += delta.y

                        if (!horizontalLocked && (abs(totalDx) > touchSlopPx || abs(totalDy) > touchSlopPx)) {
                            longPressJob.cancel()
                            isPressedForLongPress = false
                            if (totalDx < -touchSlopPx && abs(totalDx) > abs(totalDy) * 1.4f) {
                                horizontalLocked = true
                            } else {
                                break
                            }
                        }

                        if (horizontalLocked) {
                            change.consume()
                            swipeOffsetPx = totalDx.coerceIn(-swipeMaxDragPx, 0f)
                        }
                    }
                } finally {
                    longPressJob.cancel()
                    isPressedForLongPress = false
                    if (horizontalLocked && swipeOffsetPx <= -swipeTriggerPx && !longPressTriggered) {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        currentOnSwipeReply()
                    }
                    swipeOffsetPx = 0f
                }
            }
        }

    Column(
        verticalArrangement = Arrangement.spacedBy(ClarityLayout.timelineParagraphGap.dp),
        modifier = rowModifier,
    ) {
        if (!item.replyToId.isNullOrBlank()) {
            val quoteText = item.replyQuoteExcerpt?.takeIf { it.isNotBlank() }
                ?: item.replyPreviewSnippet?.takeIf { it.isNotBlank() }
                ?: "Original message"
            QuoteReplyCard(
                senderName = item.replySenderName?.takeIf { it.isNotBlank() } ?: ClarityStrings.timelineReply,
                snippet = quoteText,
            )
        }

        if (item.isRedacted) {
            Text(
                text = "Message deleted",
                style = type.bodySmall.copy(fontStyle = FontStyle.Italic),
                color = colors.textSecondary,
            )
        } else {
            val blocks = item.displayRichBlocks.ifEmpty { item.richBlocks }
            val hasMedia = !item.mediaMxcUri.isNullOrBlank()
            val showBodyText = blocks.isNotEmpty() || (!hasMedia && item.bodyPlain.isNotBlank())
            if (showBodyText) {
                if (blocks.isEmpty()) {
                    Text(
                        text = item.bodyPlain,
                        style = type.body,
                        color = colors.textPrimary,
                    )
                } else {
                    blocks.forEach { block ->
                        RichBlockView(block = block, isInsideOwnPanel = isOwn)
                    }
                }
            }

            // Media Attachment Rendering
            if (hasMedia) {
                val effectiveKind = item.mediaKind ?: when {
                    item.isVoiceNote -> FfiMediaKind.VOICE_NOTE
                    item.mediaMimeType?.startsWith("image/", ignoreCase = true) == true -> FfiMediaKind.IMAGE
                    item.mediaMimeType?.startsWith("video/", ignoreCase = true) == true -> FfiMediaKind.VIDEO
                    item.mediaMimeType?.startsWith("audio/", ignoreCase = true) == true -> FfiMediaKind.AUDIO
                    else -> FfiMediaKind.FILE
                }
                when (effectiveKind) {
                    FfiMediaKind.IMAGE -> {
                        InlineImageCard(
                            item = item,
                            localPath = localMediaPath,
                            transfer = mediaTransfer,
                            isInsideOwnPanel = isOwn,
                            onRequestMedia = { onRequestMedia(false) },
                            onOpenLightbox = onOpenMediaLightbox,
                            onCancelTransfer = onCancelMediaTransfer,
                        )
                    }
                    FfiMediaKind.VIDEO -> {
                        InlineVideoCard(
                            item = item,
                            localPath = localMediaPath,
                            transfer = mediaTransfer,
                            isInsideOwnPanel = isOwn,
                            onRequestMedia = { onRequestMedia(true) },
                            onOpenLightbox = onOpenMediaLightbox,
                            onCancelTransfer = onCancelMediaTransfer,
                        )
                    }
                    FfiMediaKind.VOICE_NOTE, FfiMediaKind.AUDIO -> {
                        InlineAudioPlayerCard(
                            item = item,
                            localPath = localMediaPath,
                            playbackState = audioState,
                            isInsideOwnPanel = isOwn,
                            onTogglePlay = {
                                if (localMediaPath == null) onRequestMedia(true)
                                onToggleAudioPlay()
                            },
                            onSeek = onSeekAudio,
                            onCycleSpeed = onCycleAudioSpeed,
                        )
                    }
                    FfiMediaKind.FILE -> {
                        InlineFileCard(
                            item = item,
                            localPath = localMediaPath,
                            transfer = mediaTransfer,
                            isInsideOwnPanel = isOwn,
                            onRequestMedia = { onRequestMedia(true) },
                        )
                    }
                }
            }

            // SSRF-safe URL Preview Card (flips to surfaceCanvas inside surfaceOwn)
            if (showLinkPreviews && firstUrl != null) {
                urlPreviews[firstUrl]?.let { preview ->
                    UrlPreviewCard(preview = preview, isInsideOwnPanel = isOwn)
                }
            }
        }

        val showDeliveryGlyph = isOwn && (isBurstEnd || item.sendState != FfiSendState.SENT)
        if (item.isEdited || showDeliveryGlyph) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (item.isEdited) {
                    Text(
                        text = ClarityStrings.timelineEdited,
                        style = type.caption,
                        color = colors.textSecondary,
                    )
                }
                if (showDeliveryGlyph) {
                    DeliveryStatusGlyph(
                        sendState = item.sendState,
                        isReadByPeer = isMessageReadByPeer(room, item),
                    )
                }
            }
        }

        // Reaction Pills (tap toggles reaction, long/extra pill opens tabbed reactors sheet)
        if (item.reactions.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.padding(top = 2.dp),
            ) {
                item.reactions.forEach { group ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .height(ClarityLayout.reactionPillHeight.dp)
                            .clip(CircleShape)
                            .background(
                                if (group.reactedByMe) colors.surfaceSelected
                                else if (isOwn) colors.surfaceCanvas
                                else colors.surfaceRaised,
                            )
                            .border(
                                width = 1.dp,
                                color = if (group.reactedByMe) colors.accent else colors.separator,
                                shape = CircleShape,
                            )
                            .clickable { onReactionClick(group.key) }
                            .padding(horizontal = 8.dp),
                    ) {
                        Text(text = group.key, style = type.caption)
                        Text(
                            text = group.count.toString(),
                            style = type.badge,
                            color = if (group.reactedByMe) colors.accent else colors.textSecondary,
                        )
                    }
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(ClarityLayout.reactionPillHeight.dp)
                        .clip(CircleShape)
                        .background(if (isOwn) colors.surfaceCanvas else colors.surfaceRaised)
                        .border(1.dp, colors.separator, CircleShape)
                        .clickable(onClick = onOpenReactors)
                        .padding(horizontal = 8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.PeopleUsers,
                        size = 13.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.timelineViewReactions,
                    )
                }
            }
        }

        // Thread replies bar (`💬 N replies ›`)
        if (item.threadReplyCount > 0u) {
            val count = item.threadReplyCount.toInt()
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .padding(top = 2.dp)
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .clickable(onClick = onOpenThread)
                    .padding(horizontal = 4.dp, vertical = 4.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.MessageThread,
                    size = 14.dp,
                    tint = colors.accent,
                )
                Text(
                    text = if (count == 1) "1 reply" else "$count replies",
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accent,
                )
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronRight,
                    size = 13.dp,
                    tint = colors.accent,
                )
            }
        }
    }
}

@Composable
private fun QuoteReplyCard(
    senderName: String,
    snippet: String,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r6.dp)
    Row(
        modifier = Modifier
            .widthIn(max = 520.dp)
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .clip(shape)
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, shape),
    ) {
        Box(
            modifier = Modifier
                .width(3.dp)
                .fillMaxHeight()
                .background(colors.accent),
        )
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
        ) {
            Text(
                text = senderName,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.accent,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = snippet,
                style = type.secondary,
                color = colors.textSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun RichBlockView(
    block: FfiRichBlock,
    isInsideOwnPanel: Boolean,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current

    when (block) {
        is FfiRichBlock.Paragraph -> {
            Text(
                text = buildInlineAnnotatedString(
                    spans = block.spans,
                    colors = colors,
                    isInsideOwnPanel = isInsideOwnPanel,
                    onOpenUrl = { openSafeBrowserUrl(context, it) },
                ),
                style = type.body,
                color = colors.textPrimary,
            )
        }
        is FfiRichBlock.Quote -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .padding(vertical = 2.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .clip(CircleShape)
                        .background(colors.textTertiary),
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    text = buildInlineAnnotatedString(
                        spans = block.spans,
                        colors = colors,
                        isInsideOwnPanel = isInsideOwnPanel,
                        onOpenUrl = { openSafeBrowserUrl(context, it) },
                    ),
                    style = type.body,
                    color = colors.textSecondary,
                )
            }
        }
        is FfiRichBlock.CodeBlock -> {
            val codeBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(codeBg)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                    .padding(10.dp),
            ) {
                Text(
                    text = block.code,
                    style = type.mono,
                    color = colors.textPrimary,
                )
            }
        }
        is FfiRichBlock.BulletList -> {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                block.items.forEach { spans ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(text = "•", style = type.body, color = colors.textSecondary)
                        Text(
                            text = buildInlineAnnotatedString(
                                spans = spans,
                                colors = colors,
                                isInsideOwnPanel = isInsideOwnPanel,
                                onOpenUrl = { openSafeBrowserUrl(context, it) },
                            ),
                            style = type.body,
                            color = colors.textPrimary,
                        )
                    }
                }
            }
        }
        is FfiRichBlock.OrderedList -> {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                block.items.forEachIndexed { idx, spans ->
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = "${block.start.toInt() + idx}.",
                            style = type.body,
                            color = colors.textSecondary,
                        )
                        Text(
                            text = buildInlineAnnotatedString(
                                spans = spans,
                                colors = colors,
                                isInsideOwnPanel = isInsideOwnPanel,
                                onOpenUrl = { openSafeBrowserUrl(context, it) },
                            ),
                            style = type.body,
                            color = colors.textPrimary,
                        )
                    }
                }
            }
        }
    }
}

private fun buildInlineAnnotatedString(
    spans: List<FfiInlineSpan>,
    colors: ClarityPalette,
    isInsideOwnPanel: Boolean,
    onOpenUrl: (String) -> Unit,
): AnnotatedString = buildAnnotatedString {
    val inlineCodeBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised
    for (span in spans) {
        when (span) {
            is FfiInlineSpan.Text -> append(span.text)
            is FfiInlineSpan.Bold -> withStyle(SpanStyle(fontWeight = FontWeight.SemiBold)) { append(span.text) }
            is FfiInlineSpan.Italic -> withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(span.text) }
            is FfiInlineSpan.Underline -> withStyle(SpanStyle(textDecoration = TextDecoration.Underline)) { append(span.text) }
            is FfiInlineSpan.Strikethrough -> withStyle(SpanStyle(textDecoration = TextDecoration.LineThrough)) { append(span.text) }
            is FfiInlineSpan.Code -> withStyle(
                SpanStyle(
                    fontFamily = FontFamily.Monospace,
                    background = inlineCodeBg,
                ),
            ) { append(span.code) }
            is FfiInlineSpan.Spoiler -> withStyle(
                SpanStyle(
                    color = colors.textSecondary,
                    background = inlineCodeBg,
                ),
            ) { append(span.text) }
            is FfiInlineSpan.Link -> {
                val link = LinkAnnotation.Url(
                    url = span.url,
                    styles = TextLinkStyles(
                        style = SpanStyle(
                            color = colors.accent,
                            textDecoration = TextDecoration.Underline,
                        ),
                    ),
                    linkInteractionListener = { onOpenUrl(span.url) },
                )
                withLink(link) { append(span.label) }
            }
            is FfiInlineSpan.StyledLink -> {
                val link = LinkAnnotation.Url(
                    url = span.url,
                    styles = TextLinkStyles(
                        style = SpanStyle(
                            color = colors.accent,
                            fontWeight = if (span.bold) FontWeight.SemiBold else FontWeight.Normal,
                            fontStyle = if (span.italic) FontStyle.Italic else FontStyle.Normal,
                            textDecoration = if (span.strikethrough) TextDecoration.LineThrough else TextDecoration.Underline,
                        ),
                    ),
                    linkInteractionListener = { onOpenUrl(span.url) },
                )
                withLink(link) { append(span.label) }
            }
        }
    }
}

@Composable
private fun DeliveryStatusGlyph(
    sendState: FfiSendState,
    isReadByPeer: Boolean,
) {
    val colors = ClarityTheme.colors
    when (sendState) {
        FfiSendState.LOCAL_ECHO -> {
            Text(text = "…", style = ClarityTheme.typography.caption, color = colors.textTertiary)
        }
        FfiSendState.FAILED -> {
            ClarityIconView(
                icon = ClarityIcon.StatusAlert,
                size = 13.dp,
                tint = colors.danger,
                contentDescription = "Failed to send",
            )
        }
        FfiSendState.SENT -> {
            if (isReadByPeer) {
                ClarityIconView(
                    icon = ClarityIcon.ActionCheckDouble,
                    size = 14.dp,
                    tint = colors.accent,
                    contentDescription = "Read",
                )
            } else {
                ClarityIconView(
                    icon = ClarityIcon.ActionCheck,
                    size = 14.dp,
                    tint = colors.textTertiary,
                    contentDescription = "Sent",
                )
            }
        }
    }
}

@Composable
private fun TelegramLongPressOverlay(
    item: FfiTimelineItem,
    isOwn: Boolean,
    isGroup: Boolean,
    quickReactions: List<String>,
    onDismiss: () -> Unit,
    onReact: (String) -> Unit,
    onOpenEmojiPicker: () -> Unit,
    onReply: () -> Unit,
    onQuote: () -> Unit,
    onReplyInThread: () -> Unit,
    onEdit: () -> Unit,
    onForward: () -> Unit,
    onCopy: () -> Unit,
    onSeenBy: () -> Unit,
    onDelete: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    val scrimAlpha = if (colors.isDark) 0.56f else 0.52f
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = scrimAlpha))
            .clickable(onClick = onDismiss)
            .padding(ClaritySpace.s20.dp),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .widthIn(max = 560.dp)
                .fillMaxWidth()
                .clickable(enabled = false, onClick = {}),
        ) {
            // Quick Reaction Strip (6 emojis from Rust topReactionEmojis + '+' picker)
            Row(
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(CircleShape)
                    .background(colors.surfaceOverlay)
                    .border(1.dp, colors.separator, CircleShape)
                    .padding(horizontal = 8.dp, vertical = 6.dp),
            ) {
                quickReactions.take(6).forEach { emoji ->
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(40.dp)
                            .clip(CircleShape)
                            .clickable { onReact(emoji) },
                    ) {
                        Text(text = emoji, style = type.title)
                    }
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(colors.surfaceRaised)
                        .clickable(onClick = onOpenEmojiPicker),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionPlus,
                        size = 18.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.timelineReactionsAdd,
                    )
                }
            }

            // Lifted Message Card — partial-text SelectionContainer lives ONLY here!
            Column(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                    .background(if (isOwn) colors.surfaceOwn else colors.surfaceOverlay)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                    .padding(14.dp),
            ) {
                Text(
                    text = item.senderName ?: ClarityStrings.headerUnknownPerson,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = if (isOwn) colors.accent else colors.textSecondary,
                )
                SelectionContainer {
                    Text(
                        text = item.displayBodyPlain(),
                        style = type.body,
                        color = colors.textPrimary,
                    )
                }
            }

            // Action Menu Card
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                    .background(colors.surfaceOverlay)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp)),
            ) {
                OverlayActionRow(icon = ClarityIcon.MessageReply, label = ClarityStrings.timelineReply, onClick = onReply)
                HorizontalDivider(color = colors.separator)
                OverlayActionRow(icon = ClarityIcon.MessageQuote, label = "Quote", onClick = onQuote)
                HorizontalDivider(color = colors.separator)
                OverlayActionRow(icon = ClarityIcon.MessageThread, label = ClarityStrings.composerPlaceholderThread, onClick = onReplyInThread)
                HorizontalDivider(color = colors.separator)
                OverlayActionRow(icon = ClarityIcon.MessageForward, label = ClarityStrings.timelineForwardMessage, onClick = onForward)
                HorizontalDivider(color = colors.separator)
                OverlayActionRow(icon = ClarityIcon.MessageCopy, label = ClarityStrings.timelineCopyMessage, onClick = onCopy)
                if (isGroup) {
                    HorizontalDivider(color = colors.separator)
                    OverlayActionRow(icon = ClarityIcon.ActionCheckDouble, label = "Seen by", onClick = onSeenBy)
                }
                if (canEditTimelineMessage(item, isOwn)) {
                    HorizontalDivider(color = colors.separator)
                    OverlayActionRow(icon = ClarityIcon.MessageEdit, label = ClarityStrings.timelineEditMessage, onClick = onEdit)
                }
                if (canDeleteTimelineMessage(item, isOwn)) {
                    HorizontalDivider(color = colors.separator)
                    OverlayActionRow(
                        icon = ClarityIcon.MessageDelete,
                        label = ClarityStrings.timelineDeleteMessage,
                        tint = colors.danger,
                        onClick = onDelete,
                    )
                }
            }
        }
    }
}

@Composable
private fun OverlayActionRow(
    icon: ClarityIcon,
    label: String,
    tint: Color = ClarityTheme.colors.textPrimary,
    onClick: () -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = tint)
        Text(text = label, style = ClarityTheme.typography.body, color = tint)
    }
}

private data class MentionCandidate(
    val actorId: String?,
    val displayName: String,
    val disambiguator: String?,
)

@Composable
private fun ComposerBar(
    roomTitle: String,
    text: String,
    composerMode: ComposerMode,
    stagedAttachments: List<StagedAttachment>,
    roomMembers: List<FfiRoomMember>,
    isRecordingVoiceNote: Boolean,
    onTextChanged: (String) -> Unit,
    onComposerFocusChanged: (Boolean) -> Unit,
    onClearMode: () -> Unit,
    onInsertMention: (actorId: String?, displayName: String) -> Unit,
    onRemoveAttachment: (String) -> Unit,
    onOpenAttachPicker: () -> Unit,
    onStartVoiceRecord: () -> Unit,
    onCancelVoiceRecord: () -> Unit,
    onFinishVoiceRecord: () -> Unit,
    onSend: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    val mentionQuery = remember(text) { extractTrailingMentionQuery(text) }
    val mentionMatches = remember(mentionQuery, roomMembers) {
        val q = mentionQuery?.second?.lowercase() ?: return@remember emptyList<MentionCandidate>()
        val uniqueMembers = roomMembers.distinctBy { it.actorId }
        val nameCounts = uniqueMembers
            .mapNotNull { it.displayName?.trim()?.lowercase()?.takeIf { n -> n.isNotEmpty() } }
            .groupingBy { it }
            .eachCount()
        buildList {
            if ("everyone".contains(q)) {
                add(MentionCandidate(actorId = null, displayName = "everyone", disambiguator = null))
            }
            uniqueMembers.forEach { m ->
                val name = m.displayName?.trim()?.takeIf { it.isNotBlank() } ?: return@forEach
                if (q.isEmpty() || name.lowercase().contains(q) || m.matrixUserId.lowercase().contains(q)) {
                    val isDuplicate = (nameCounts[name.lowercase()] ?: 0) > 1
                    val handle = m.matrixUserId.removePrefix("@").substringBefore(":").takeIf { it.isNotBlank() }
                    add(
                        MentionCandidate(
                            actorId = m.actorId,
                            displayName = name,
                            disambiguator = if (isDuplicate) handle ?: m.avatarMonogram else null,
                        ),
                    )
                }
            }
        }.take(5)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceCanvas)
            .padding(horizontal = 10.dp, vertical = 8.dp),
    ) {
        // @Mentions autocomplete strip
        if (mentionMatches.isNotEmpty()) {
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 8.dp),
            ) {
                items(mentionMatches, key = { it.actorId ?: "everyone" }) { candidate ->
                    val chipText = if (candidate.disambiguator != null) {
                        "@${candidate.displayName} · ${candidate.disambiguator}"
                    } else {
                        "@${candidate.displayName}"
                    }
                    Text(
                        text = chipText,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceSelected)
                            .clickable { onInsertMention(candidate.actorId, candidate.displayName) }
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
            }
        }

        // Reply / Quote / Edit Mode Banner
        when (composerMode) {
            is ComposerMode.Reply -> {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 8.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .background(colors.surfaceRaised)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(28.dp)
                            .background(colors.accent, CircleShape),
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = ClarityStrings.timelineReplyTo.replace(
                                "{name}",
                                composerMode.target.senderName ?: ClarityStrings.headerUnknownPerson,
                            ),
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accent,
                            maxLines = 1,
                        )
                        Text(
                            text = composerMode.quoteExcerpt ?: composerMode.target.bodyPlain,
                            style = type.secondary,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.signinCancel,
                        modifier = Modifier.clickable(onClick = onClearMode),
                    )
                }
            }
            is ComposerMode.Edit -> {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 8.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .background(colors.surfaceRaised)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.MessageEdit, size = 16.dp, tint = colors.accent)
                    Text(
                        text = ClarityStrings.timelineEditMessage,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                        modifier = Modifier.weight(1f),
                    )
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.signinCancel,
                        modifier = Modifier.clickable(onClick = onClearMode),
                    )
                }
            }
            ComposerMode.Normal -> {}
        }

        // Staged Attachments Strip
        if (stagedAttachments.isNotEmpty()) {
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 8.dp),
            ) {
                items(stagedAttachments, key = { it.id }) { att ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        ClarityIconView(
                            icon = when {
                                att.mimeType.startsWith("image/", ignoreCase = true) -> ClarityIcon.ComposerImage
                                att.mimeType.startsWith("video/", ignoreCase = true) -> ClarityIcon.ComposerVideo
                                else -> ClarityIcon.ComposerFile
                            },
                            size = 16.dp,
                            tint = colors.accent,
                        )
                        Text(
                            text = att.filename,
                            style = type.caption,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.widthIn(max = 140.dp),
                        )
                        ClarityIconView(
                            icon = ClarityIcon.ActionClose,
                            size = 14.dp,
                            tint = colors.textSecondary,
                            contentDescription = "Remove attachment",
                            modifier = Modifier.clickable { onRemoveAttachment(att.id) },
                        )
                    }
                }
            }
        }

        if (isRecordingVoiceNote) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r20.dp))
                    .background(colors.danger.copy(alpha = 0.12f))
                    .border(1.dp, colors.danger.copy(alpha = 0.4f), RoundedCornerShape(ClarityRadius.r20.dp))
                    .padding(horizontal = 14.dp, vertical = 8.dp),
            ) {
                ClarityIconView(icon = ClarityIcon.ComposerMic, size = 18.dp, tint = colors.danger)
                Text(
                    text = "Recording voice message…",
                    style = type.bodySmall,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = ClarityStrings.signinCancel,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textSecondary,
                    modifier = Modifier.clickable(onClick = onCancelVoiceRecord).padding(horizontal = 6.dp, vertical = 4.dp),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(colors.accent)
                        .clickable(onClick = onFinishVoiceRecord),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ComposerSend,
                        size = 18.dp,
                        tint = colors.textOnAccent,
                        contentDescription = ClarityStrings.a11ySendMessage,
                    )
                }
            }
        } else {
            Row(
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onOpenAttachPicker)
                        .semantics { contentDescription = ClarityStrings.a11yAttachFile },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ComposerAttach,
                        size = 20.dp,
                        tint = colors.textSecondary,
                    )
                }

                Box(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(ClarityRadius.r20.dp))
                        .background(colors.surfaceRaised)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r20.dp))
                        .padding(horizontal = 14.dp, vertical = 10.dp)
                        .semantics { contentDescription = ClarityStrings.a11yMessageComposer },
                ) {
                    if (text.isEmpty()) {
                        Text(
                            text = if (stagedAttachments.isNotEmpty()) {
                                ClarityStrings.composerPlaceholderCaption
                            } else {
                                ClarityStrings.composerPlaceholderChat.replace("{name}", roomTitle)
                            },
                            style = type.body,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    BasicTextField(
                        value = text,
                        onValueChange = onTextChanged,
                        maxLines = 5,
                        textStyle = type.body.copy(color = colors.textPrimary),
                        cursorBrush = SolidColor(colors.accent),
                        modifier = Modifier
                            .fillMaxWidth()
                            .onFocusChanged { onComposerFocusChanged(it.isFocused) },
                    )
                }

                val canSend = text.isNotBlank() || stagedAttachments.isNotEmpty()
                if (canSend) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .background(colors.accent)
                            .clickable(onClick = onSend)
                            .semantics { contentDescription = ClarityStrings.a11ySendMessage },
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.ComposerSend,
                            size = 18.dp,
                            tint = colors.textOnAccent,
                        )
                    }
                } else {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .background(colors.surfaceRaised)
                            .clickable(onClick = onStartVoiceRecord),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.ComposerMic,
                            size = 19.dp,
                            tint = colors.accent,
                            contentDescription = ClarityStrings.mediaVoiceMessage,
                        )
                    }
                }
            }
        }
    }
}
