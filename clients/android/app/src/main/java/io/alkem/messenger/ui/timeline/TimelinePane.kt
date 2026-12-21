package io.alkem.messenger.ui.timeline

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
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
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.InspectorMode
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
import io.alkem.messenger.ui.ClarityBreakpoint
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSendState
import uniffi.alkemio_ffi.FfiTimelineItem
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * A contiguous sender turn in the Clarity "4 · 8 · 16" timeline stream.
 *
 * Own turns render inside ONE continuous opaque `surfaceOwn` panel (`r10` outer corners,
 * zero interior seams between messages in the burst).
 */
data class TimelineTurn(
    val id: String,
    val senderId: String,
    val isOwn: Boolean,
    val startsNewDay: Boolean,
    val items: List<FfiTimelineItem>,
)

fun groupTimelineIntoTurns(
    items: List<FfiTimelineItem>,
    myActorId: String?,
): List<TimelineTurn> {
    if (items.isEmpty()) return emptyList()
    val turns = mutableListOf<TimelineTurn>()
    var currentItems = mutableListOf<FfiTimelineItem>()
    var currentSender: String? = null
    var currentDayStart = false

    for (item in items) {
        val startsNewTurn = currentSender == null ||
            item.senderId != currentSender ||
            item.startsNewDayUtc ||
            !item.isGroupedWithPrevious

        if (startsNewTurn && currentItems.isNotEmpty()) {
            val first = currentItems.first()
            turns.add(
                TimelineTurn(
                    id = first.id,
                    senderId = first.senderId,
                    isOwn = myActorId != null && first.senderId == myActorId,
                    startsNewDay = currentDayStart,
                    items = currentItems.toList(),
                ),
            )
            currentItems = mutableListOf()
        }

        if (currentItems.isEmpty()) {
            currentSender = item.senderId
            currentDayStart = item.startsNewDayUtc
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
                items = currentItems.toList(),
            ),
        )
    }
    return turns
}

fun isMessageReadByPeer(room: FfiRoomSummary?, item: FfiTimelineItem): Boolean {
    if (room == null) return false
    if (item.sendState != FfiSendState.SENT) return false
    val peerReadUpTo = room.peerReadUpToTsMs ?: return false
    return peerReadUpTo >= item.timestampMs
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TimelinePane(
    uiState: AlkemioUiState,
    breakpoint: ClarityBreakpoint,
    onBack: (() -> Unit)?,
    onToggleInfo: () -> Unit,
    onComposerTextChanged: (String) -> Unit,
    onSendMessage: () -> Unit,
    onSetReplyTarget: (FfiTimelineItem?) -> Unit,
    onToggleReaction: (FfiTimelineItem, String) -> Unit,
    onRedactMessage: (FfiTimelineItem) -> Unit,
    onLoadMessageReaders: suspend (roomId: String, messageId: String) -> List<FfiMessageReader>,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current

    val room = uiState.selectedRoom
    val myActorId = uiState.myProfile?.id
    val turns = remember(uiState.timeline, myActorId) {
        groupTimelineIntoTurns(uiState.timeline, myActorId)
    }
    val listState = rememberLazyListState()

    var longPressedItem by remember { mutableStateOf<FfiTimelineItem?>(null) }
    var confirmDeleteItem by remember { mutableStateOf<FfiTimelineItem?>(null) }
    var seenByReaders by remember { mutableStateOf<List<FfiMessageReader>?>(null) }

    BackHandler(enabled = longPressedItem != null) {
        longPressedItem = null
    }

    val newestItemId = uiState.timeline.lastOrNull()?.id
    var lastScrolledRoomId by remember { mutableStateOf<String?>(null) }
    var lastHandledSendNonce by remember { mutableLongStateOf(uiState.ownSendNonce) }

    // Scroll to the true bottom sentinel ONLY on room switch, own send, or when already near bottom.
    // Never yanks the user while reading older history.
    LaunchedEffect(uiState.selectedRoomId, newestItemId, uiState.ownSendNonce) {
        if (turns.isEmpty()) return@LaunchedEffect
        val roomChanged = lastScrolledRoomId != uiState.selectedRoomId
        val ownMessageSent = lastHandledSendNonce != uiState.ownSendNonce
        val layoutInfo = listState.layoutInfo
        val lastVisibleIndex = layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
        val isNearBottom = layoutInfo.totalItemsCount <= 1 || lastVisibleIndex >= layoutInfo.totalItemsCount - 2

        if (roomChanged || ownMessageSent || isNearBottom) {
            listState.scrollToItem(turns.size)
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
                        text = "Select a chat to start messaging",
                        style = type.bodySmall,
                        color = colors.textSecondary,
                    )
                }
            }
        } else {
            // On Compact phone (where bottom bar is hidden in pushed chat), clear BOTH
            // system navigation bar and IME cleanly on targetSdk 35 edge-to-edge.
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
                // Timeline Header
                TimelineHeader(
                    room = room,
                    avatarPath = room.avatarMxc?.let { uiState.mediaPathCache[it] },
                    showBackButton = onBack != null,
                    isInfoOpen = uiState.inspectorMode == InspectorMode.RoomInfo,
                    onBack = onBack,
                    onToggleInfo = onToggleInfo,
                )

                HorizontalDivider(color = colors.separator)

                // Timeline Stream ("4 · 8 · 16" Rhythm, NO SelectionContainer on rows!)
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
                    LazyColumn(
                        state = listState,
                        contentPadding = PaddingValues(vertical = ClaritySpace.s16.dp),
                        verticalArrangement = Arrangement.spacedBy(breakpoint.timelineTurnGap),
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .semantics { contentDescription = ClarityStrings.a11yMessageTimeline },
                    ) {
                        items(items = turns, key = { it.id }) { turn ->
                            TimelineTurnBlock(
                                turn = turn,
                                room = room,
                                breakpoint = breakpoint,
                                mediaPathCache = uiState.mediaPathCache,
                                onSwipeReply = { item -> onSetReplyTarget(item) },
                                onLongPress = { item -> longPressedItem = item },
                                onReactionClick = { item, emoji -> onToggleReaction(item, emoji) },
                            )
                        }
                        // Bottom sentinel item so scrollToItem(turns.size) always reveals the bottom
                        // of the newest message even inside a tall multi-message turn.
                        item(key = "timeline-bottom-anchor") {
                            Spacer(Modifier.height(0.dp))
                        }
                    }
                }

                HorizontalDivider(color = colors.separator)

                // Composer Bar
                ComposerBar(
                    roomTitle = room.title,
                    text = uiState.composerText,
                    replyTarget = uiState.replyTarget,
                    onTextChanged = onComposerTextChanged,
                    onClearReply = { onSetReplyTarget(null) },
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
                    onReply = {
                        longPressedItem = null
                        onSetReplyTarget(target)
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

    // "Seen by" Bottom Sheet (100% local SQLite list_message_readers)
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
                                    color = colors.textTertiary,
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // Delete confirmation dialog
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
    showBackButton: Boolean,
    isInfoOpen: Boolean,
    onBack: (() -> Unit)?,
    onToggleInfo: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .height(56.dp)
            .background(colors.surfaceCanvas)
            .padding(horizontal = 12.dp),
    ) {
        if (showBackButton && onBack != null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(40.dp)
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
                presence = if (room.kind == FfiRoomKind.DIRECT) room.peerPresence else null,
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

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(40.dp)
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

@Composable
private fun TimelineTurnBlock(
    turn: TimelineTurn,
    room: FfiRoomSummary,
    breakpoint: ClarityBreakpoint,
    mediaPathCache: Map<String, String>,
    onSwipeReply: (FfiTimelineItem) -> Unit,
    onLongPress: (FfiTimelineItem) -> Unit,
    onReactionClick: (FfiTimelineItem, String) -> Unit,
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

        val panelShape = RoundedCornerShape(ClarityRadius.r10.dp)
        // Own panel bleeds outward by `ownBleed` (8 dp) so own avatars and text align
        // at the EXACT same x-coordinate (`20 dp` / `66 dp`) as peer turns.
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
            // Turn Header (Avatar + Sender Name + Timestamp)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                ClarityAvatar(
                    monogram = first.senderAvatarMonogram,
                    colorIndex = first.senderAvatarColorIndex,
                    size = 36.dp,
                    localImagePath = first.senderAvatarMxc?.let { mediaPathCache[it] },
                    presenceBorderColor = if (turn.isOwn) colors.surfaceOwn else colors.surfaceCanvas,
                )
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

            // Messages within the burst (zero interior seams inside surfaceOwn!)
            turn.items.forEachIndexed { idx, item ->
                val isBurstEnd = idx == turn.items.lastIndex
                TimelineMessageRow(
                    item = item,
                    room = room,
                    isOwn = turn.isOwn,
                    isBurstEnd = isBurstEnd,
                    onSwipeReply = { onSwipeReply(item) },
                    onLongPress = { onLongPress(item) },
                    onReactionClick = { emoji -> onReactionClick(item, emoji) },
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TimelineMessageRow(
    item: FfiTimelineItem,
    room: FfiRoomSummary,
    isOwn: Boolean,
    isBurstEnd: Boolean,
    onSwipeReply: () -> Unit,
    onLongPress: () -> Unit,
    onReactionClick: (String) -> Unit,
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

    // 160 ms press-in scale(0.975) + surfacePressed r6 feedback on 240 ms long-press
    val pressScale by animateFloatAsState(
        targetValue = if (isPressedForLongPress) 0.975f else 1f,
        animationSpec = tween(durationMillis = 160),
        label = "messagePressScale",
    )

    val rowModifier = Modifier
        .fillMaxWidth()
        .padding(start = 46.dp) // Align body neatly with sender name after 36dp avatar + 10dp gap
        .offset { IntOffset(swipeOffsetPx.roundToInt(), 0) }
        .scale(pressScale)
        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
        .background(if (isPressedForLongPress) colors.surfacePressed else Color.Transparent)
        .pointerInput(item.id) {
            // Combined strictly-horizontal swipe-left-to-reply + 240ms long-press without stealing vertical scroll
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false)
                var totalDx = 0f
                var totalDy = 0f
                var horizontalLocked = false
                var longPressTriggered = false

                val longPressJob = gestureScope.launch {
                    delay(80L)
                    isPressedForLongPress = true
                    delay(160L) // Total 240 ms hold
                    longPressTriggered = true
                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                    currentOnLongPress()
                }

                try {
                    while (true) {
                        val event = awaitPointerEvent(PointerEventPass.Main)
                        val change = event.changes.firstOrNull { it.id == down.id } ?: break
                        if (!change.pressed) {
                            break
                        }
                        val delta = change.positionChange()
                        totalDx += delta.x
                        totalDy += delta.y

                        if (!horizontalLocked && (abs(totalDx) > touchSlopPx || abs(totalDy) > touchSlopPx)) {
                            longPressJob.cancel()
                            isPressedForLongPress = false
                            // Strictly horizontal swipe-left: never hijack vertical LazyColumn scroll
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
        // Unconditional outlined surfaceCanvas Quote-Reply card (flips cleanly inside surfaceOwn!)
        if (!item.replyToId.isNullOrBlank()) {
            val quoteText = item.replyQuoteExcerpt?.takeIf { it.isNotBlank() }
                ?: item.replyPreviewSnippet?.takeIf { it.isNotBlank() }
                ?: "Original message"
            QuoteReplyCard(
                senderName = item.replySenderName?.takeIf { it.isNotBlank() } ?: "Reply",
                snippet = quoteText,
            )
        }

        if (item.isRedacted) {
            Text(
                text = "Message deleted",
                style = type.bodySmall.copy(fontStyle = FontStyle.Italic),
                color = colors.textTertiary,
            )
        } else {
            val blocks = item.displayRichBlocks.ifEmpty { item.richBlocks }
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

        // Metadata tail: edited marker + burst-end ✓ / ✓✓ checkmarks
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
                        color = colors.textTertiary,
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

        // Reaction Pills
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

    when (block) {
        is FfiRichBlock.Paragraph -> {
            Text(
                text = buildInlineAnnotatedString(block.spans, colors),
                style = type.body,
                color = colors.textPrimary,
            )
        }
        is FfiRichBlock.Quote -> {
            // Typed Markdown blockquote: unfilled, 3 dp textTertiary bar, textSecondary text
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
                    text = buildInlineAnnotatedString(block.spans, colors),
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
                            text = buildInlineAnnotatedString(spans, colors),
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
                            text = buildInlineAnnotatedString(spans, colors),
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
    colors: io.alkem.messenger.design.ClarityPalette,
): AnnotatedString = buildAnnotatedString {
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
                    background = colors.surfaceRaised,
                ),
            ) { append(" ${span.code} ") }
            is FfiInlineSpan.Spoiler -> withStyle(
                SpanStyle(
                    color = colors.textSecondary,
                    background = colors.surfaceRaised,
                ),
            ) { append(span.text) }
            is FfiInlineSpan.Link -> withStyle(
                SpanStyle(
                    color = colors.accent,
                    textDecoration = TextDecoration.Underline,
                ),
            ) { append(span.label) }
            is FfiInlineSpan.StyledLink -> withStyle(
                SpanStyle(
                    color = colors.accent,
                    fontWeight = if (span.bold) FontWeight.SemiBold else FontWeight.Normal,
                    fontStyle = if (span.italic) FontStyle.Italic else FontStyle.Normal,
                    textDecoration = when {
                        span.strikethrough -> TextDecoration.LineThrough
                        else -> TextDecoration.Underline
                    },
                ),
            ) { append(span.label) }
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
    onReply: () -> Unit,
    onCopy: () -> Unit,
    onSeenBy: () -> Unit,
    onDelete: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.42f))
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
            // Quick Reaction Strip (6 emojis from Rust topReactionEmojis)
            Row(
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(CircleShape)
                    .background(colors.surfaceOverlay)
                    .border(1.dp, colors.separator, CircleShape)
                    .padding(horizontal = 8.dp, vertical = 8.dp),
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
                        text = item.bodyPlain,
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
                OverlayActionRow(icon = ClarityIcon.MessageCopy, label = ClarityStrings.timelineCopyMessage, onClick = onCopy)
                if (isGroup) {
                    HorizontalDivider(color = colors.separator)
                    OverlayActionRow(icon = ClarityIcon.ActionCheckDouble, label = "Seen by", onClick = onSeenBy)
                }
                if (isOwn && !item.isRedacted) {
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
            .padding(horizontal = 16.dp, vertical = 13.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = tint)
        Text(text = label, style = ClarityTheme.typography.body, color = tint)
    }
}

@Composable
private fun ComposerBar(
    roomTitle: String,
    text: String,
    replyTarget: FfiTimelineItem?,
    onTextChanged: (String) -> Unit,
    onClearReply: () -> Unit,
    onSend: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceCanvas)
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) {
        if (replyTarget != null) {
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
                            replyTarget.senderName ?: ClarityStrings.headerUnknownPerson,
                        ),
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                        maxLines = 1,
                    )
                    Text(
                        text = replyTarget.bodyPlain,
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
                    contentDescription = "Cancel reply",
                    modifier = Modifier.clickable(onClick = onClearReply),
                )
            }
        }

        Row(
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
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
                        text = ClarityStrings.composerPlaceholderChat.replace("{name}", roomTitle),
                        style = type.body,
                        color = colors.textTertiary,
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
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            val canSend = text.isNotBlank()
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(42.dp)
                    .clip(CircleShape)
                    .background(if (canSend) colors.accent else colors.surfaceRaised)
                    .clickable(enabled = canSend, onClick = onSend)
                    .semantics { contentDescription = ClarityStrings.a11ySendMessage },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerSend,
                    size = 18.dp,
                    tint = if (canSend) colors.textOnAccent else colors.textTertiary,
                )
            }
        }
    }
}
