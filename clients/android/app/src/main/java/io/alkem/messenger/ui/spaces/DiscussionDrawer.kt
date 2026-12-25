package io.alkem.messenger.ui.spaces

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.ActiveDiscussionState
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.ui.trackTextInputFocus
import io.alkem.messenger.ui.timeline.ClarityRichBlockView
import io.alkem.messenger.ui.timeline.LinkifiedText
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiTimelineItem

private val PHONE_SHEET_HEIGHT_DETENTS = floatArrayOf(0.14f, 0.58f, 0.94f)

/**
 * Strips leading Markdown quote lines (`> ...`) so the 1-line peek preview shows the actual
 * reply prose rather than raw quote syntax (`> Estimated...`).
 */
internal fun formatDiscussionPeekExcerpt(bodyPlain: String): String {
    val lines = bodyPlain.lines()
    val nonQuote = lines
        .dropWhile { it.trimStart().startsWith(">") }
        .joinToString(" ") { it.trim() }
        .trim()
    if (nonQuote.isNotEmpty()) return nonQuote
    return lines
        .joinToString(" ") { it.trimStart().removePrefix(">").trim() }
        .trim()
}

/**
 * Unscrimmed 72–96 dp Peek Comments bar (`docs/SPACES-UX-CONCEPT.md` §3.1 #9):
 * Shows discussion subject + latest cleaned excerpt with NO composer and NO grey scrim dimming
 * the reader above. Dragging up or tapping transitions cleanly to Half height; dragging down dismisses.
 */
@Composable
fun DiscussionPeekBar(
    discussion: ActiveDiscussionState,
    onExpand: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val density = LocalDensity.current
    val stepThresholdPx = with(density) { 36.dp.toPx() }
    val dismissThresholdPx = with(density) { 56.dp.toPx() }
    val latest = discussion.timeline.lastOrNull()
    val latestExcerpt = if (latest != null) {
        val author = latest.senderName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson
        val cleaned = formatDiscussionPeekExcerpt(latest.bodyPlain)
        if (cleaned.isNotEmpty()) "$author: $cleaned" else author
    } else if (discussion.isConnecting) {
        ClarityStrings.spacesUpdatesConnecting
    } else {
        ClarityStrings.spacesEmptyList
    }
    val shape = RoundedCornerShape(topStart = 14.dp, topEnd = 14.dp)

    Surface(
        shape = shape,
        color = colors.surfaceSidebar,
        shadowElevation = 6.dp,
        modifier = modifier
            .fillMaxWidth()
            .border(1.dp, colors.separator, shape)
            .navigationBarsPadding(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .height(82.dp)
                .clickable(onClick = onExpand)
                .pointerInput(discussion.roomId) {
                    var accumulatedY = 0f
                    detectVerticalDragGestures(
                        onDragStart = { accumulatedY = 0f },
                        onVerticalDrag = { _, dragAmount -> accumulatedY += dragAmount },
                        onDragEnd = {
                            when {
                                accumulatedY < -stepThresholdPx -> onExpand()
                                accumulatedY > dismissThresholdPx -> onDismiss()
                            }
                        },
                    )
                }
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 6.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 6.dp),
            ) {
                Box(
                    modifier = Modifier
                        .width(34.dp)
                        .height(4.dp)
                        .clip(CircleShape)
                        .background(colors.textTertiary.copy(alpha = 0.45f)),
                )
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.SpacesDiscussion,
                    size = 18.dp,
                    tint = colors.accentText,
                )
                Column(
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    Text(
                        text = "${discussion.title} · ${ClarityStrings.spacesComments} (${discussion.timeline.size})",
                        style = type.rowTitle,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = latestExcerpt,
                        style = type.secondary,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronUp,
                    size = 16.dp,
                    tint = colors.textSecondary,
                )
            }
        }
    }
}

/**
 * 3-step height Phone Discussion bottom sheet (`Peek` 72–96 dp without composer or scrim / `Half` / `Full`)
 * with matching `surfaceSidebar` container (zero white handle seam), `imePadding()` +
 * `navigationBarsPadding()` so the composer grows 1–5 lines cleanly and quotes render as a
 * removable 1-line chip (`docs/SPACES-UX-CONCEPT.md` §3.1 #9).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PhoneDiscussionBottomSheet(
    discussion: ActiveDiscussionState,
    mediaPathCache: Map<String, String>,
    initialDetentIndex: Int = 1,
    detentIndexOverride: Int? = null,
    onDetentIndexChanged: ((Int) -> Unit)? = null,
    isWatched: Boolean? = null,
    isTogglingWatch: Boolean = false,
    onToggleWatch: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    onOpenLink: (String) -> Unit = {},
    onComposerTextChanged: (String) -> Unit,
    onClearQuote: () -> Unit = {},
    onSend: () -> Unit,
    onToggleReaction: (FfiTimelineItem, String) -> Unit,
) {
    val colors = ClarityTheme.colors
    var internalDetentIndex by remember(discussion.roomId, initialDetentIndex) {
        mutableIntStateOf(initialDetentIndex.coerceIn(0, PHONE_SHEET_HEIGHT_DETENTS.lastIndex))
    }
    val detentIndex = (detentIndexOverride ?: internalDetentIndex)
        .coerceIn(0, PHONE_SHEET_HEIGHT_DETENTS.lastIndex)

    fun updateDetent(next: Int) {
        val clamped = next.coerceIn(0, PHONE_SHEET_HEIGHT_DETENTS.lastIndex)
        internalDetentIndex = clamped
        onDetentIndexChanged?.invoke(clamped)
    }

    if (detentIndex == 0) {
        Box(modifier = Modifier.fillMaxSize()) {
            DiscussionPeekBar(
                discussion = discussion,
                onExpand = { updateDetent(1) },
                onDismiss = onDismiss,
                modifier = Modifier.align(Alignment.BottomCenter),
            )
        }
        return
    }

    val heightFraction = PHONE_SHEET_HEIGHT_DETENTS[detentIndex]
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val density = LocalDensity.current
    val stepThresholdPx = with(density) { 48.dp.toPx() }

    fun stepDetentByDrag(totalDragY: Float) {
        when {
            totalDragY < -stepThresholdPx && detentIndex < PHONE_SHEET_HEIGHT_DETENTS.lastIndex -> {
                updateDetent(detentIndex + 1)
            }
            totalDragY > stepThresholdPx && detentIndex > 0 -> {
                updateDetent(detentIndex - 1)
            }
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.surfaceSidebar,
        dragHandle = {
            // Supports both vertical drag gestures (Peek <-> Half <-> Full) and tap-to-cycle
            // across all 3 sheet heights with zero white handle seam.
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceSidebar)
                    .sizeIn(minHeight = 32.dp)
                    .pointerInput(detentIndex) {
                        var accumulatedY = 0f
                        detectVerticalDragGestures(
                            onDragStart = { accumulatedY = 0f },
                            onVerticalDrag = { _, dragAmount -> accumulatedY += dragAmount },
                            onDragEnd = { stepDetentByDrag(accumulatedY) },
                        )
                    }
                    .clickable {
                        updateDetent((detentIndex + 1) % PHONE_SHEET_HEIGHT_DETENTS.size)
                    }
                    .semantics { contentDescription = "Resize discussion sheet" },
            ) {
                Box(
                    modifier = Modifier
                        .width(36.dp)
                        .height(4.dp)
                        .clip(CircleShape)
                        .background(colors.textTertiary.copy(alpha = 0.45f)),
                )
            }
        },
    ) {
        DiscussionPanel(
            discussion = discussion,
            mediaPathCache = mediaPathCache,
            showHeader = true,
            showCloseButton = true,
            isWatched = isWatched,
            isTogglingWatch = isTogglingWatch,
            onToggleWatch = onToggleWatch,
            onClose = onDismiss,
            onOpenLink = onOpenLink,
            onComposerTextChanged = onComposerTextChanged,
            onClearQuote = onClearQuote,
            onSend = onSend,
            onToggleReaction = onToggleReaction,
            headerDragModifier = Modifier.pointerInput(detentIndex) {
                var accumulatedY = 0f
                detectVerticalDragGestures(
                    onDragStart = { accumulatedY = 0f },
                    onVerticalDrag = { _, dragAmount -> accumulatedY += dragAmount },
                    onDragEnd = { stepDetentByDrag(accumulatedY) },
                )
            },
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(heightFraction)
                .navigationBarsPadding()
                .imePadding(),
        )
    }
}

/**
 * Reusable on-demand Discussion surface (Post Comments, Space Updates, Document Discussion,
 * and Notification `/context` Deep-Link viewer).
 *
 * Uses `RoomInterest` lifecycle owned by `AlkemioStore` so leases are strictly released on close.
 */
@Composable
fun DiscussionPanel(
    discussion: ActiveDiscussionState,
    mediaPathCache: Map<String, String>,
    showHeader: Boolean = true,
    showCloseButton: Boolean = true,
    isWatched: Boolean? = null,
    isTogglingWatch: Boolean = false,
    onToggleWatch: (() -> Unit)? = null,
    onClose: () -> Unit,
    onOpenLink: (String) -> Unit = {},
    onComposerTextChanged: (String) -> Unit,
    onClearQuote: () -> Unit = {},
    onSend: () -> Unit,
    onToggleReaction: (FfiTimelineItem, String) -> Unit,
    headerDragModifier: Modifier = Modifier,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val listState = rememberLazyListState()

    // Auto-scroll to exact highlighted message when opened from `/context` deep-link
    LaunchedEffect(discussion.roomId, discussion.highlightedMessageId, discussion.timeline.size) {
        val targetId = discussion.highlightedMessageId
        if (!targetId.isNullOrBlank()) {
            val idx = discussion.timeline.indexOfFirst { it.id == targetId }
            if (idx >= 0) {
                listState.scrollToItem(idx)
            }
        } else if (discussion.timeline.isNotEmpty()) {
            listState.scrollToItem(discussion.timeline.lastIndex)
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceSidebar),
    ) {
        if (showHeader) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .then(headerDragModifier)
                    .padding(start = ClaritySpace.s16.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.SpacesDiscussion,
                    size = 18.dp,
                    tint = colors.accent,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = discussion.title,
                        style = type.rowTitle,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = when {
                            discussion.isConnecting -> ClarityStrings.spacesUpdatesConnecting
                            discussion.kind == FfiRoomKind.UPDATES -> ClarityStrings.spacesScopeUpdates
                            else -> ClarityStrings.spacesDiscussion
                        },
                        style = type.caption,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                if (onToggleWatch != null && isWatched != null) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable(enabled = !isTogglingWatch, onClick = onToggleWatch)
                            .semantics {
                                contentDescription = if (isWatched) {
                                    ClarityStrings.spacesRoomWatching
                                } else {
                                    ClarityStrings.spacesRoomWatch
                                }
                            },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (isWatched) colors.surfaceSelected else colors.surfaceCanvas)
                                .border(
                                    1.dp,
                                    if (isWatched) colors.accent else colors.separator,
                                    CircleShape,
                                )
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.NavActivity,
                                size = 13.dp,
                                tint = if (isWatched) colors.accentText else colors.textSecondary,
                            )
                            Text(
                                text = if (isWatched) ClarityStrings.spacesRoomWatching else ClarityStrings.spacesRoomWatch,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = if (isWatched) colors.accentText else colors.textSecondary,
                            )
                        }
                    }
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
                        ClarityIconView(
                            icon = ClarityIcon.ActionClose,
                            size = 16.dp,
                            tint = colors.textSecondary,
                        )
                    }
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        ) {
            when {
                discussion.isConnecting && discussion.timeline.isEmpty() -> {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.align(Alignment.Center),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(22.dp),
                            strokeWidth = 2.dp,
                            color = colors.accent,
                        )
                        Text(
                            text = ClarityStrings.spacesUpdatesConnecting,
                            style = type.caption,
                            color = colors.textSecondary,
                        )
                    }
                }
                !discussion.errorMessage.isNullOrBlank() && discussion.timeline.isEmpty() -> {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .align(Alignment.Center)
                            .padding(ClaritySpace.s24.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.StatusAlert,
                            size = 22.dp,
                            tint = colors.warning,
                        )
                        Text(
                            text = discussion.errorMessage,
                            style = type.secondary,
                            color = colors.textSecondary,
                        )
                    }
                }
                discussion.timeline.isEmpty() -> {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .align(Alignment.Center)
                            .padding(ClaritySpace.s24.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.SpacesDiscussion,
                            size = 24.dp,
                            tint = colors.textTertiary,
                        )
                        Text(
                            text = if (discussion.kind == FfiRoomKind.UPDATES) {
                                ClarityStrings.spacesUpdatesEmpty
                            } else {
                                ClarityStrings.spacesEmptyList
                            },
                            style = type.secondary,
                            color = colors.textSecondary,
                        )
                    }
                }
                else -> {
                    LazyColumn(
                        state = listState,
                        contentPadding = PaddingValues(ClaritySpace.s12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        items(items = discussion.timeline, key = { it.id }) { item ->
                            DiscussionMessageCard(
                                item = item,
                                isHighlighted = item.id == discussion.highlightedMessageId,
                                canReact = discussion.canReact,
                                avatarPath = item.senderAvatarMxc?.let { mediaPathCache[it] },
                                onOpenLink = onOpenLink,
                                onToggleReaction = { emoji -> onToggleReaction(item, emoji) },
                            )
                        }
                    }
                }
            }
        }

        if (discussion.canSend) {
            HorizontalDivider(color = colors.separator)
            Column(
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = ClaritySpace.s12.dp, vertical = 8.dp),
            ) {
                val quote = discussion.quotedExcerpt?.takeIf { it.isNotBlank() }
                if (quote != null) {
                    // Removable 1-line quote chip (never raw `> text` in the input field, §3.1 #9)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .padding(start = 10.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .width(2.5.dp)
                                .height(18.dp)
                                .clip(CircleShape)
                                .background(colors.accent),
                        )
                        Text(
                            text = quote,
                            style = type.caption.copy(fontStyle = FontStyle.Italic),
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable(onClick = onClearQuote)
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
                Row(
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    OutlinedTextField(
                        value = discussion.composerText,
                        onValueChange = onComposerTextChanged,
                        placeholder = {
                            Text(
                                text = ClarityStrings.spacesWriteCommentPlaceholder,
                                style = type.bodySmall,
                                color = colors.textSecondary,
                            )
                        },
                        textStyle = type.bodySmall.copy(color = colors.textPrimary),
                        keyboardOptions = ClarityProseKeyboardOptions,
                        minLines = 1,
                        maxLines = 5,
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = colors.accent,
                            unfocusedBorderColor = colors.separator,
                            focusedContainerColor = colors.surfaceRaised,
                            unfocusedContainerColor = colors.surfaceRaised,
                            cursorColor = colors.accent,
                        ),
                        modifier = Modifier
                            .weight(1f)
                            .trackTextInputFocus()
                            .testTag("discussion_composer_input"),
                    )
                    val canSubmit = discussion.composerText.isNotBlank() && !discussion.isSending
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(48.dp)
                            .clip(CircleShape)
                            .background(if (canSubmit) colors.accent else colors.surfaceRaised)
                            .border(1.dp, if (canSubmit) colors.accent else colors.separator, CircleShape)
                            .clickable(enabled = canSubmit, onClick = onSend)
                            .semantics { contentDescription = ClarityStrings.spacesPollSubmit },
                    ) {
                        if (discussion.isSending) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = colors.textOnAccent,
                            )
                        } else {
                            ClarityIconView(
                                icon = ClarityIcon.ComposerSend,
                                size = 18.dp,
                                tint = if (canSubmit) colors.textOnAccent else colors.textTertiary,
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DiscussionMessageCard(
    item: FfiTimelineItem,
    isHighlighted: Boolean,
    canReact: Boolean,
    avatarPath: String?,
    onOpenLink: (String) -> Unit,
    onToggleReaction: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
    // Maintain >= 4.5:1 WCAG AA contrast for links & timestamps on highlighted comment cards in both Light & Dark
    val cardBackground = when {
        !isHighlighted -> colors.surfaceRaised
        !colors.isDark -> Color(0xFFEBF4F6)
        else -> colors.surfaceSelected
    }
    val highlightLinkColor = colors.accentText

    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(cardBackground)
            .border(
                width = if (isHighlighted) 1.5.dp else 1.dp,
                color = if (isHighlighted) colors.accent else colors.separator,
                shape = cardShape,
            )
            .padding(ClaritySpace.s12.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = item.senderAvatarMonogram,
                colorIndex = item.senderAvatarColorIndex,
                size = 28.dp,
                localImagePath = avatarPath,
                presenceBorderColor = cardBackground,
            )
            Text(
                text = item.senderName ?: ClarityStrings.headerUnknownPerson,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = formatMessageTime(item.timestampMs),
                style = type.badge,
                color = colors.textSecondary,
            )
        }

        val blocks = item.displayRichBlocks.ifEmpty { item.richBlocks }
        if (blocks.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                blocks.forEach { block ->
                    ClarityRichBlockView(
                        block = block,
                        isInsideOwnPanel = false,
                        textStyle = type.bodySmall,
                        linkColor = highlightLinkColor,
                        onOpenLink = onOpenLink,
                    )
                }
            }
        } else {
            val lines = item.bodyPlain.lines()
            val quoteLines = lines.takeWhile { it.trimStart().startsWith(">") }
            val restBody = lines.drop(quoteLines.size).joinToString("\n").trim()

            if (quoteLines.isNotEmpty()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .background(colors.surfaceCanvas)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(18.dp)
                            .clip(CircleShape)
                            .background(colors.accent),
                    )
                    Spacer(Modifier.width(8.dp))
                    LinkifiedText(
                        text = quoteLines.joinToString("\n") { it.trimStart().removePrefix(">").trim() },
                        style = type.caption.copy(fontStyle = FontStyle.Italic),
                        color = colors.textSecondary,
                        linkColor = highlightLinkColor,
                        onOpenLink = onOpenLink,
                    )
                }
            }

            if (restBody.isNotEmpty() || quoteLines.isEmpty()) {
                LinkifiedText(
                    text = restBody.ifEmpty { item.bodyPlain },
                    style = type.bodySmall,
                    color = colors.textPrimary,
                    linkColor = highlightLinkColor,
                    onOpenLink = onOpenLink,
                )
            }
        }

        if (item.reactions.isNotEmpty() || canReact) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                item.reactions.forEach { reaction ->
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable(enabled = canReact) { onToggleReaction(reaction.key) },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (reaction.reactedByMe) colors.surfaceSelected else colors.surfaceCanvas)
                                .border(
                                    width = 1.dp,
                                    color = if (reaction.reactedByMe) colors.accent else colors.separator,
                                    shape = CircleShape,
                                )
                                .padding(horizontal = 9.dp, vertical = 4.dp),
                        ) {
                            Text(text = reaction.key, style = type.caption)
                            Text(
                                text = reaction.count.toString(),
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = if (reaction.reactedByMe) colors.accent else colors.textSecondary,
                            )
                        }
                    }
                }
                if (canReact) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onToggleReaction("👍") }
                            .semantics { contentDescription = "Add reaction" },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceCanvas)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(horizontal = 9.dp, vertical = 5.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.MessageReact,
                                size = 14.dp,
                                tint = colors.textSecondary,
                            )
                        }
                    }
                }
            }
        }
    }
}
