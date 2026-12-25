package io.alkem.messenger.ui.activity

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import io.alkem.messenger.core.ActivityBriefingGroupView
import io.alkem.messenger.core.ActivityFeedFilter
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.formatActivityGroupReason
import io.alkem.messenger.core.formatActivitySinceLabel
import io.alkem.messenger.core.formatActivitySinceSubtitle
import io.alkem.messenger.core.resolveActivityFeedTapForItem
import io.alkem.messenger.core.resolveActivityOpenTargetForItem
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatCompactTimestamp
import io.alkem.messenger.ui.spaces.PollCardModule
import io.alkem.messenger.ui.trackTextInputFocus
import uniffi.alkemio_ffi.FfiActivityFeedTapAction
import uniffi.alkemio_ffi.FfiActivityOpenTargetAction
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiPostItem

/**
 * Calm Finite Activity Briefing (`docs/SPACES-UX-CONCEPT.md` §3.4, `WP-M7-1e`):
 * - Header: `Activity`, quiet subtitle `Since yesterday · N Spaces`, Search & `⋯` menu (`Show`:
 *   Everything / Mentions / Invitations / Unread only; `Mark all as read`). Zero visible filter chip
 *   bar or manual refresh button; active filter renders as a single removable chip (`Mentions ×`).
 * - Subject-first 2-line cards: Line 1 = `<Work title> · N new` + time; Line 2 = `<Real Space name> · <reason>`.
 *   Zero inline buttons on collapsed group cards (only Invitations & Phone compact ballot have inline actions).
 * - Finish line: `✓ That's everything`, followed by one quiet line `Still open (n) · Earlier ›`.
 * - Phone thumb-zone `Next (n)` floating pill above tab bar; Tablet polls vote ONLY in detail pane.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ActivityFeedScreen(
    uiState: AlkemioUiState,
    isCompact: Boolean,
    showCloseButton: Boolean,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onClose: () -> Unit,
    onRefresh: () -> Unit,
    onLoadMore: () -> Unit,
    onSelectFilter: (ActivityFeedFilter) -> Unit,
    onSearchQueryChanged: (String) -> Unit = {},
    onToggleStillOpenExpanded: () -> Unit = {},
    onSetEarlierScreenVisible: (Boolean) -> Unit = {},
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    onMarkAllRead: () -> Unit,
    onToggleRead: (String) -> Unit = {},
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit = { _, _, _ -> },
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
    onStartQueue: () -> Unit = {},
    onToggleGroupExpanded: (groupId: String) -> Unit = {},
    onMarkGroupRead: (itemIds: List<String>) -> Unit = {},
    onReachedFinishLine: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val displayedItems = uiState.filteredAlkemioNotifications
    val briefing = uiState.activityBriefing
    val summary = briefing.summary

    var searchExpanded by remember { mutableStateOf(uiState.activitySearchQuery.isNotBlank()) }
    var showOverflowMenu by remember { mutableStateOf(false) }

    // Dedicated Earlier screen (Phone pushes; Tablet replaces briefing list with Back, §3.4)
    if (uiState.showActivityEarlierScreen) {
        Column(
            modifier = modifier
                .fillMaxSize()
                .background(colors.surfaceSidebar),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(56.dp)
                    .padding(horizontal = 4.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable { onSetEarlierScreenVisible(false) }
                        .semantics { contentDescription = ClarityStrings.spacesCmdJourneyBack },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronLeft,
                        size = 20.dp,
                        tint = colors.accentText,
                    )
                }
                Text(
                    text = ClarityStrings.activityEarlier,
                    style = type.title,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
            }
            HorizontalDivider(color = colors.separator)
            if (briefing.earlierGroups.isEmpty()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp),
                ) {
                    Text(
                        text = ClarityStrings.feedEmptyTitle,
                        style = type.secondary,
                        color = colors.textSecondary,
                    )
                }
            } else {
                LazyColumn(
                    contentPadding = PaddingValues(ClaritySpace.s12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                ) {
                    items(items = briefing.earlierGroups, key = { "ea-screen-${it.groupId}" }) { groupView ->
                        BriefingGroupOrRow(
                            groupView = groupView,
                            uiState = uiState,
                            isCompact = isCompact,
                            allowInlinePoll = false,
                            resolveChatRoomId = resolveChatRoomId,
                            onSelectNotification = onSelectNotification,
                            onOpenNotification = onOpenNotification,
                            onRespondInvitation = onRespondInvitation,
                            onToggleGroupExpanded = onToggleGroupExpanded,
                            onMarkGroupRead = onMarkGroupRead,
                            onToggleRead = onToggleRead,
                        )
                    }
                }
            }
        }
        return
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceSidebar),
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Calm Header: Activity + `Since yesterday · N Spaces` + Search + `⋯` menu (§3.4)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = ClaritySpace.s16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = ClarityStrings.navActivity,
                        style = if (isCompact) type.display else type.title,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = formatActivitySinceSubtitle(
                            distinctSpaceCount = summary.distinctSpaceCount,
                            sinceLabel = formatActivitySinceLabel(uiState.lastBriefingCaughtUpMs),
                        ),
                        style = type.caption,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable {
                            searchExpanded = !searchExpanded
                            if (!searchExpanded && uiState.activitySearchQuery.isNotEmpty()) {
                                onSearchQueryChanged("")
                            }
                        }
                        .semantics { contentDescription = ClarityStrings.inspectorSearch },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionSearch,
                        size = 18.dp,
                        tint = if (searchExpanded) colors.accentText else colors.textSecondary,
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
                        Text(
                            text = ClarityStrings.activityFilterShow.uppercase(),
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textSecondary,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                        )
                        listOf(
                            ActivityFeedFilter.All to ClarityStrings.activityFilterEverything,
                            ActivityFeedFilter.Mentions to ClarityStrings.feedTabMentions,
                            ActivityFeedFilter.Invitations to ClarityStrings.feedTabInvitations,
                            ActivityFeedFilter.Unread to ClarityStrings.activityFilterUnreadOnly,
                        ).forEach { (filter, label) ->
                            val selected = uiState.activityFilter == filter
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        text = label,
                                        style = type.bodySmall.copy(
                                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                                        ),
                                        color = if (selected) colors.accentText else colors.textPrimary,
                                    )
                                },
                                trailingIcon = if (selected) {
                                    { ClarityIconView(icon = ClarityIcon.ActionCheck, size = 15.dp, tint = colors.accentText) }
                                } else {
                                    null
                                },
                                onClick = {
                                    showOverflowMenu = false
                                    onSelectFilter(filter)
                                },
                            )
                        }
                        HorizontalDivider(color = colors.separator)
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = ClarityStrings.feedMarkAllRead,
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(icon = ClarityIcon.ActionCheckDouble, size = 15.dp, tint = colors.textSecondary)
                            },
                            onClick = {
                                showOverflowMenu = false
                                onMarkAllRead()
                            },
                        )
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

            if (searchExpanded) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = ClaritySpace.s16.dp, vertical = 4.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .background(colors.surfaceCanvas)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionSearch, size = 15.dp, tint = colors.textSecondary)
                    BasicTextField(
                        value = uiState.activitySearchQuery,
                        onValueChange = onSearchQueryChanged,
                        singleLine = true,
                        textStyle = type.bodySmall.copy(color = colors.textPrimary),
                        cursorBrush = SolidColor(colors.accent),
                        keyboardOptions = ClaritySearchKeyboardOptions,
                        modifier = Modifier
                            .weight(1f)
                            .trackTextInputFocus()
                            .testTag("activity_search_input"),
                        decorationBox = { inner ->
                            if (uiState.activitySearchQuery.isEmpty()) {
                                Text(
                                    text = ClarityStrings.navActivity,
                                    style = type.bodySmall,
                                    color = colors.textSecondary,
                                )
                            }
                            inner()
                        },
                    )
                    if (uiState.activitySearchQuery.isNotEmpty()) {
                        ClarityIconView(
                            icon = ClarityIcon.ActionClose,
                            size = 14.dp,
                            tint = colors.textSecondary,
                            modifier = Modifier.clickable { onSearchQueryChanged("") },
                        )
                    }
                }
            }

            // Active non-default filter shown as a single removable chip (`Mentions ×`, §3.4)
            if (uiState.activityFilter != ActivityFeedFilter.All) {
                val filterLabel = when (uiState.activityFilter) {
                    ActivityFeedFilter.Unread -> ClarityStrings.activityFilterUnreadOnly
                    ActivityFeedFilter.Mentions -> ClarityStrings.feedTabMentions
                    ActivityFeedFilter.Invitations -> ClarityStrings.feedTabInvitations
                    ActivityFeedFilter.All -> ClarityStrings.activityFilterEverything
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = ClaritySpace.s16.dp, vertical = 2.dp),
                ) {
                    Box(
                        contentAlignment = Alignment.CenterStart,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onSelectFilter(ActivityFeedFilter.All) },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceSelected)
                                .border(1.dp, colors.accent, CircleShape)
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        ) {
                            Text(
                                text = filterLabel,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                            )
                            ClarityIconView(
                                icon = ClarityIcon.ActionClose,
                                size = 12.dp,
                                tint = colors.accentText,
                            )
                        }
                    }
                }
            }

            HorizontalDivider(color = colors.separator)

            // Feed Body with Pull-to-Refresh (§3.4, B7)
            PullToRefreshBox(
                isRefreshing = uiState.isLoadingAlkemioNotifications && displayedItems.isNotEmpty(),
                onRefresh = onRefresh,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
            when {
                !uiState.alkemioNotificationsError.isNullOrBlank() && displayedItems.isEmpty() -> {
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
                            ClarityIconView(icon = ClarityIcon.StatusAlert, size = 24.dp, tint = colors.warning)
                            Text(
                                text = ClarityStrings.feedErrorLoading,
                                style = type.rowTitle,
                                color = colors.textPrimary,
                            )
                            Text(
                                text = uiState.alkemioNotificationsError,
                                style = type.caption,
                                color = colors.textSecondary,
                                textAlign = TextAlign.Center,
                            )
                            Button(
                                onClick = onRefresh,
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = colors.accent,
                                    contentColor = colors.textOnAccent,
                                ),
                            ) {
                                Text(ClarityStrings.actionTryAgain)
                            }
                        }
                    }
                }
                uiState.isLoadingAlkemioNotifications && displayedItems.isEmpty() -> {
                    Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize()) {
                        CircularProgressIndicator(modifier = Modifier.size(24.dp), strokeWidth = 2.dp, color = colors.accent)
                    }
                }
                displayedItems.isEmpty() -> {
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
                            ClarityIconView(icon = ClarityIcon.NavActivity, size = 28.dp, tint = colors.textSecondary)
                            Text(text = ClarityStrings.feedEmptyTitle, style = type.rowTitle, color = colors.textPrimary)
                            Text(
                                text = ClarityStrings.feedEmptyBody,
                                style = type.secondary,
                                color = colors.textSecondary,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
                else -> {
                    LazyColumn(
                        contentPadding = PaddingValues(
                            start = ClaritySpace.s12.dp,
                            end = ClaritySpace.s12.dp,
                            top = ClaritySpace.s12.dp,
                            bottom = ClaritySpace.s16.dp,
                        ),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxSize()
                            .testTag("activity_feed_list"),
                    ) {
                        if (briefing.needsYouGroups.isNotEmpty()) {
                            item(key = "section-needs-you") {
                                BriefingSectionLabel(label = ClarityStrings.activityNeedsYou)
                            }
                            items(items = briefing.needsYouGroups, key = { "ny-${it.groupId}" }) { groupView ->
                                BriefingGroupOrRow(
                                    groupView = groupView,
                                    uiState = uiState,
                                    isCompact = isCompact,
                                    // Phone renders compact inline ballot; Tablet votes ONLY in detail pane (§3.4)!
                                    allowInlinePoll = isCompact,
                                    resolveChatRoomId = resolveChatRoomId,
                                    onSelectNotification = onSelectNotification,
                                    onOpenNotification = onOpenNotification,
                                    onRespondInvitation = onRespondInvitation,
                                    onTogglePollOption = onTogglePollOption,
                                    onSubmitPollVote = onSubmitPollVote,
                                    onToggleGroupExpanded = onToggleGroupExpanded,
                                    onMarkGroupRead = onMarkGroupRead,
                                    onToggleRead = onToggleRead,
                                )
                            }
                        }

                        if (briefing.movedGroups.isNotEmpty()) {
                            item(key = "section-moved") {
                                BriefingSectionLabel(label = ClarityStrings.activityMoved)
                            }
                            items(items = briefing.movedGroups, key = { "mv-${it.groupId}" }) { groupView ->
                                BriefingGroupOrRow(
                                    groupView = groupView,
                                    uiState = uiState,
                                    isCompact = isCompact,
                                    allowInlinePoll = false,
                                    resolveChatRoomId = resolveChatRoomId,
                                    onSelectNotification = onSelectNotification,
                                    onOpenNotification = onOpenNotification,
                                    onRespondInvitation = onRespondInvitation,
                                    onToggleGroupExpanded = onToggleGroupExpanded,
                                    onMarkGroupRead = onMarkGroupRead,
                                    onToggleRead = onToggleRead,
                                )
                            }
                        }

                        // Calm finite finish line: `✓ That's everything` (§3.4)
                        item(key = "divider-all-caught-up") {
                            LaunchedEffect(Unit) {
                                onReachedFinishLine()
                            }
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 8.dp, horizontal = 4.dp),
                            ) {
                                HorizontalDivider(color = colors.separator, modifier = Modifier.weight(1f))
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(colors.surfaceRaised)
                                        .border(1.dp, colors.separator, CircleShape)
                                        .padding(horizontal = 10.dp, vertical = 4.dp),
                                ) {
                                    ClarityIconView(icon = ClarityIcon.ActionCheck, size = 12.dp, tint = colors.success)
                                    Text(
                                        text = ClarityStrings.activityAllCaughtUp,
                                        style = type.badge.copy(fontWeight = FontWeight.Medium),
                                        color = colors.textSecondary,
                                    )
                                }
                                HorizontalDivider(color = colors.separator, modifier = Modifier.weight(1f))
                            }
                        }

                        // One quiet row below finish line: `Still open (n) · Earlier ›` (§3.4)
                        if (briefing.stillOpenGroups.isNotEmpty() || briefing.earlierGroups.isNotEmpty()) {
                            item(key = "section-still-open-earlier-row") {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 4.dp),
                                ) {
                                    if (briefing.stillOpenGroups.isNotEmpty()) {
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                                            modifier = Modifier
                                                .heightIn(min = 48.dp)
                                                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                                .clickable(onClick = onToggleStillOpenExpanded)
                                                .padding(horizontal = 6.dp),
                                        ) {
                                            Text(
                                                text = ClarityStrings.activityStillOpenCount
                                                    .replace("{count}", briefing.stillOpen.size.toString()),
                                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                                color = colors.textSecondary,
                                            )
                                            ClarityIconView(
                                                icon = if (uiState.isActivityStillOpenExpanded) {
                                                    ClarityIcon.ActionChevronUp
                                                } else {
                                                    ClarityIcon.ActionChevronDown
                                                },
                                                size = 13.dp,
                                                tint = colors.textSecondary,
                                            )
                                        }
                                    }
                                    if (briefing.stillOpenGroups.isNotEmpty() && briefing.earlierGroups.isNotEmpty()) {
                                        Text(text = "·", style = type.caption, color = colors.textSecondary)
                                    }
                                    if (briefing.earlierGroups.isNotEmpty()) {
                                        Box(
                                            contentAlignment = Alignment.Center,
                                            modifier = Modifier
                                                .heightIn(min = 48.dp)
                                                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                                .clickable { onSetEarlierScreenVisible(true) }
                                                .padding(horizontal = 6.dp),
                                        ) {
                                            Text(
                                                text = ClarityStrings.activityEarlierDisclosure,
                                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                                color = colors.accentText,
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        if (briefing.stillOpenGroups.isNotEmpty() && uiState.isActivityStillOpenExpanded) {
                            item(key = "section-still-open") {
                                BriefingSectionLabel(label = ClarityStrings.activityStillOpen)
                            }
                            items(items = briefing.stillOpenGroups, key = { "so-${it.groupId}" }) { groupView ->
                                BriefingGroupOrRow(
                                    groupView = groupView,
                                    uiState = uiState,
                                    isCompact = isCompact,
                                    allowInlinePoll = false,
                                    resolveChatRoomId = resolveChatRoomId,
                                    onSelectNotification = onSelectNotification,
                                    onOpenNotification = onOpenNotification,
                                    onRespondInvitation = onRespondInvitation,
                                    onToggleGroupExpanded = onToggleGroupExpanded,
                                    onMarkGroupRead = onMarkGroupRead,
                                    onToggleRead = onToggleRead,
                                )
                            }
                        }

                        if (uiState.alkemioNotificationsHasMore) {
                            item(key = "load-more") {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 8.dp),
                                ) {
                                    TextButton(
                                        onClick = onLoadMore,
                                        enabled = !uiState.isLoadingAlkemioNotifications,
                                    ) {
                                        Text(
                                            text = ClarityStrings.feedLoadMore,
                                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                            color = colors.accentText,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
            }
            // Docked Phone thumb-zone `Next (n)` footer above tab bar (§3.1 #1) — zero overlap with cards or inline Accept/Decline/Submit buttons!
            if (isCompact && briefing.needsYou.isNotEmpty() && !uiState.showActivityEarlierScreen) {
                HorizontalDivider(color = colors.separator)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.surfaceSidebar)
                        .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
                ) {
                    Text(
                        text = ClarityStrings.activityNeedsYou,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textSecondary,
                    )
                    Surface(
                        shape = CircleShape,
                        color = colors.accent,
                        shadowElevation = 2.dp,
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .clickable(onClick = onStartQueue),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                        ) {
                            Text(
                                text = "${ClarityStrings.activityQueueNext} (${summary.needsYouBadgeCount})",
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.textOnAccent,
                            )
                            ClarityIconView(
                                icon = ClarityIcon.ActionChevronRight,
                                size = 14.dp,
                                tint = colors.textOnAccent,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun BriefingSectionLabel(label: String) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Text(
        text = label.uppercase(),
        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
        color = colors.textSecondary,
        modifier = Modifier.padding(start = 4.dp, top = 6.dp, bottom = 2.dp),
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun BriefingGroupOrRow(
    groupView: ActivityBriefingGroupView,
    uiState: AlkemioUiState,
    isCompact: Boolean,
    allowInlinePoll: Boolean = false,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit,
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
    onToggleGroupExpanded: (String) -> Unit,
    onMarkGroupRead: (List<String>) -> Unit,
    onToggleRead: (String) -> Unit = {},
) {
    if (!groupView.isGrouped) {
        BriefingNotificationRow(
            groupView = groupView,
            uiState = uiState,
            isCompact = isCompact,
            allowInlinePoll = allowInlinePoll,
            resolveChatRoomId = resolveChatRoomId,
            onSelectNotification = onSelectNotification,
            onOpenNotification = onOpenNotification,
            onRespondInvitation = onRespondInvitation,
            onTogglePollOption = onTogglePollOption,
            onSubmitPollVote = onSubmitPollVote,
            onToggleRead = onToggleRead,
        )
        return
    }

    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val group = groupView.group
    val isExpanded = groupView.groupId in uiState.expandedActivityGroupIds
    val primary = groupView.primaryItem
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
    val hasSelectedChild = !isCompact && groupView.items.any { it.id == uiState.selectedNotificationId }
    val cardBg = if (hasSelectedChild && !isExpanded) colors.surfaceSelected else colors.surfaceCanvas
    val cardBorder = if (hasSelectedChild && !isExpanded) colors.accent else colors.separator
    val secondaryInk = if (hasSelectedChild && !isExpanded) colors.textPrimary else colors.textSecondary
    val workTitle = group.targetTitle?.takeIf { it.isNotBlank() } ?: primary.title
    val spaceName = group.targetSpaceName?.trim()?.takeIf { it.isNotEmpty() && !it.equals("Spaces", ignoreCase = true) }
    val reasonLine = formatActivityGroupReason(group, fallbackBody = primary.body)
    var showContextMenu by remember { mutableStateOf(false) }

    Column(modifier = Modifier.fillMaxWidth()) {
        Column(
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .clip(cardShape)
                .background(cardBg)
                .border(1.dp, cardBorder, cardShape)
                .combinedClickable(
                    onClick = {
                        // Tapping the card routes `group.primaryItemId` (mention-first per §3.4)
                        // through the unified Rust `resolveActivityFeedTap` contract.
                        handleActivityFeedItemTap(
                            item = primary,
                            isCompact = isCompact,
                            resolveChatRoomId = resolveChatRoomId,
                            onSelectNotification = onSelectNotification,
                            onOpenNotification = onOpenNotification,
                        )
                    },
                    onLongClick = { showContextMenu = true },
                )
                .padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                // Up to 3 compact overlapped avatars (+ `+N` chip) with primary on top so monograms stay crisp & titles get wider space
                Box {
                    val distinctItems = groupView.items.distinctBy { it.actorName ?: it.id }
                    val shown = distinctItems.take(3)
                    val extra = (distinctItems.size - 3).coerceAtLeast(0)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy((-5).dp),
                    ) {
                        shown.forEachIndexed { idx, member ->
                            Box(
                                modifier = Modifier
                                    .zIndex((shown.size - idx).toFloat())
                                    .clip(CircleShape)
                                    .border(1.5.dp, cardBg, CircleShape),
                            ) {
                                ClarityAvatar(
                                    monogram = member.actorAvatarMonogram,
                                    colorIndex = member.actorAvatarColorIndex,
                                    size = 24.dp,
                                    localImagePath = member.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
                                    presenceBorderColor = cardBg,
                                )
                            }
                        }
                        if (extra > 0) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .background(colors.surfaceRaised)
                                    .border(1.5.dp, cardBg, CircleShape),
                            ) {
                                Text(
                                    text = "+$extra",
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.textSecondary,
                                )
                            }
                        }
                    }
                    if (group.unreadCount > 0u) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.TopStart)
                                .zIndex(10f)
                                .offset(x = (-1).dp, y = (-1).dp)
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(colors.accent),
                        )
                    }
                }

                // Subject-first 2-line content (§3.4)
                Column(
                    verticalArrangement = Arrangement.spacedBy(3.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    // Line 1: `<Work title>` (truncates before count!) + `· N new` (strictly when unread > 0!) + time
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.weight(1f),
                        ) {
                            Text(
                                text = workTitle,
                                style = type.rowTitle.copy(
                                    fontWeight = if (group.unreadCount > 0u) FontWeight.SemiBold else FontWeight.Medium,
                                ),
                                color = colors.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false),
                            )
                            if (group.unreadCount > 0u) {
                                val countSuffix = " · " + ClarityStrings.activityGroupNewSuffix
                                    .replace("{count}", group.unreadCount.toString())
                                Text(
                                    text = countSuffix,
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.accentText,
                                    maxLines = 1,
                                )
                            }
                        }
                        Text(
                            text = formatCompactTimestamp(group.latestCreatedAtMs),
                            style = type.badge,
                            color = secondaryInk,
                            maxLines = 1,
                        )
                    }

                    // Line 2: `<Real Space name>` · `<reason>` flowing cleanly across up to 2 lines so mentions never clip
                    val clampedSpace = spaceName?.let { name ->
                        if (name.length > 22) name.take(21).trimEnd() + "…" else name
                    }
                    Text(
                        text = buildAnnotatedString {
                            if (clampedSpace != null) {
                                withStyle(
                                    SpanStyle(
                                        color = if (hasSelectedChild && !isExpanded) colors.textPrimary else colors.accentText,
                                        fontWeight = FontWeight.SemiBold,
                                    ),
                                ) {
                                    append(clampedSpace)
                                }
                                if (reasonLine.isNotBlank()) {
                                    withStyle(SpanStyle(color = secondaryInk)) {
                                        append(" · ")
                                    }
                                }
                            }
                            withStyle(SpanStyle(color = secondaryInk)) {
                                append(reasonLine)
                            }
                        },
                        style = type.secondary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                // Trailing chevron expands/collapses group (48 dp target; NO inline buttons on collapsed card!)
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable { onToggleGroupExpanded(groupView.groupId) }
                        .semantics {
                            contentDescription = if (isExpanded) {
                                ClarityStrings.activityGroupCollapse
                            } else {
                                ClarityStrings.activityGroupExpand.replace("{count}", group.totalCount.toString())
                            }
                        },
                ) {
                    ClarityIconView(
                        icon = if (isExpanded) ClarityIcon.ActionChevronDown else ClarityIcon.ActionChevronRight,
                        size = 16.dp,
                        tint = colors.textSecondary,
                    )
                }
            }

            // Context menu on long-press (Mark as read lives here, not as inline button on collapsed card)
            DropdownMenu(
                expanded = showContextMenu,
                onDismissRequest = { showContextMenu = false },
                containerColor = colors.surfaceOverlay,
            ) {
                if (group.unreadCount > 0u) {
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.feedMarkRead, style = type.bodySmall, color = colors.textPrimary) },
                        leadingIcon = { ClarityIconView(icon = ClarityIcon.ActionCheck, size = 15.dp, tint = colors.accentText) },
                        onClick = {
                            showContextMenu = false
                            onMarkGroupRead(group.itemIds)
                        },
                    )
                }
                DropdownMenuItem(
                    text = {
                        Text(
                            text = if (isExpanded) ClarityStrings.activityGroupCollapse else ClarityStrings.activityGroupExpand.replace("{count}", group.totalCount.toString()),
                            style = type.bodySmall,
                            color = colors.textPrimary,
                        )
                    },
                    onClick = {
                        showContextMenu = false
                        onToggleGroupExpanded(groupView.groupId)
                    },
                )
            }

            // Expanded group: up to 5 compact 1–2 line child rows (`Author · time · excerpt`), never repeating Space or parent title!
            if (isExpanded) {
                HorizontalDivider(color = colors.separator)
                val visibleChildren = groupView.items.take(5)
                val overflowCount = (groupView.items.size - 5).coerceAtLeast(0)
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    visibleChildren.forEach { child ->
                        val childSelected = !isCompact && uiState.selectedNotificationId == child.id
                        val author = child.actorName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson
                        val excerpt = child.body.trim()
                            .removePrefix("$author mentioned you:")
                            .removePrefix("$author replied:")
                            .removePrefix("$author commented:")
                            .trim()
                        val timeText = formatCompactTimestamp(child.createdAtMs)
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                .background(if (childSelected) colors.surfaceSelected else Color.Transparent)
                                .clickable {
                                    handleActivityFeedItemTap(
                                        item = child,
                                        isCompact = isCompact,
                                        resolveChatRoomId = resolveChatRoomId,
                                        onSelectNotification = onSelectNotification,
                                        onOpenNotification = onOpenNotification,
                                    )
                                }
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                        ) {
                            ClarityAvatar(
                                monogram = child.actorAvatarMonogram,
                                colorIndex = child.actorAvatarColorIndex,
                                size = 24.dp,
                                localImagePath = child.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
                                presenceBorderColor = if (childSelected) colors.surfaceSelected else cardBg,
                            )
                            Text(
                                text = buildAnnotatedString {
                                    withStyle(
                                        SpanStyle(
                                            color = colors.textPrimary,
                                            fontWeight = FontWeight.SemiBold,
                                        ),
                                    ) {
                                        append(author)
                                    }
                                    withStyle(SpanStyle(color = colors.textSecondary)) {
                                        append(" · ")
                                        append(timeText)
                                    }
                                    if (excerpt.isNotEmpty()) {
                                        withStyle(
                                            SpanStyle(
                                                color = if (childSelected) colors.textPrimary else colors.textSecondary,
                                            ),
                                        ) {
                                            append(" · ")
                                            append(excerpt)
                                        }
                                    }
                                },
                                style = type.secondary,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                    if (overflowCount > 0) {
                        Box(
                            contentAlignment = Alignment.CenterStart,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .clickable {
                                    when (
                                        resolveActivityOpenTargetForItem(
                                            item = primary,
                                            matchedChatRoomId = resolveChatRoomId(primary),
                                            experimentalSpacesEnabled = uiState.appPreferences.experimentalSpacesEnabled,
                                            supportsStandaloneCommentSheet = true,
                                            forceBrowser = false,
                                        )
                                    ) {
                                        FfiActivityOpenTargetAction.OPEN_DOCUMENT,
                                        FfiActivityOpenTargetAction.OPEN_CHAT_ROOM,
                                        FfiActivityOpenTargetAction.OPEN_COMMENT_DEEP_LINK,
                                        FfiActivityOpenTargetAction.OPEN_SPACE,
                                        -> onOpenNotification(primary)
                                        FfiActivityOpenTargetAction.OPEN_BROWSER,
                                        FfiActivityOpenTargetAction.NONE,
                                        -> onSelectNotification(primary.id)
                                    }
                                }
                                .padding(horizontal = 8.dp),
                        ) {
                            Text(
                                text = ClarityStrings.activityGroupMoreInDiscussion
                                    .replace("{count}", overflowCount.toString()),
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                            )
                        }
                    }
                }
            }
        }

        // Subtle stacked card depth lip when collapsed
        if (!isExpanded) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp)
                    .height(4.dp)
                    .clip(RoundedCornerShape(bottomStart = ClarityRadius.r6.dp, bottomEnd = ClarityRadius.r6.dp))
                    .background(colors.surfaceRaised)
                    .border(
                        width = 0.75.dp,
                        color = colors.separator,
                        shape = RoundedCornerShape(bottomStart = ClarityRadius.r6.dp, bottomEnd = ClarityRadius.r6.dp),
                    ),
            )
        }
    }
}

@Composable
private fun BriefingNotificationRow(
    groupView: ActivityBriefingGroupView,
    uiState: AlkemioUiState,
    isCompact: Boolean,
    allowInlinePoll: Boolean = false,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit,
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
    onToggleRead: (String) -> Unit = {},
) {
    val item = groupView.primaryItem
    val reasonLine = formatActivityGroupReason(groupView.group, fallbackBody = item.body)
    val isSelectedRow = !isCompact && uiState.selectedNotificationId == item.id
    val inviteAction = uiState.activeInvitationActionFor(item)
    val showInviteActions = inviteAction != null
    val isResponding = inviteAction != null && inviteAction.requestId in uiState.respondingRequestIds
    val inlinePollPost = if (allowInlinePoll) {
        item.targetPostId?.let { uiState.activityPollsByPostId[it] }?.takeIf { it.poll != null }
    } else {
        null
    }

    NotificationCard(
        item = item,
        reasonLine = reasonLine,
        isSelected = isSelectedRow,
        avatarPath = item.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
        showInlineInviteActions = showInviteActions,
        isRespondingInvite = isResponding,
        onAcceptInvite = {
            inviteAction?.let { act ->
                onRespondInvitation(act.requestId, act.acceptEvent, item.id)
            }
        },
        onDeclineInvite = {
            inviteAction?.let { act ->
                onRespondInvitation(act.requestId, act.rejectEvent, item.id)
            }
        },
        inlinePollPost = inlinePollPost,
        inlinePollDraft = inlinePollPost?.let { uiState.pollDraftSelections[it.id] },
        isSubmittingPoll = inlinePollPost?.let { it.id in uiState.submittingPollPostIds } == true,
        onTogglePollOption = { optId ->
            if (inlinePollPost != null) onTogglePollOption(inlinePollPost.id, optId)
        },
        onSubmitPollVote = {
            if (inlinePollPost != null) onSubmitPollVote(inlinePollPost.id)
        },
        onToggleRead = { onToggleRead(item.id) },
        onClick = {
            handleActivityFeedItemTap(
                item = item,
                isCompact = isCompact,
                resolveChatRoomId = resolveChatRoomId,
                onSelectNotification = onSelectNotification,
                onOpenNotification = onOpenNotification,
            )
        },
        onDoubleClick = { onOpenNotification(item) },
    )
}

private fun handleActivityFeedItemTap(
    item: FfiAlkemioNotificationItem,
    isCompact: Boolean,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    forceBrowser: Boolean = false,
) {
    when (
        resolveActivityFeedTapForItem(
            item = item,
            matchedChatRoomId = resolveChatRoomId(item),
            isCompactPhone = isCompact,
            forceBrowser = forceBrowser,
        )
    ) {
        FfiActivityFeedTapAction.OPEN_DOCUMENT,
        FfiActivityFeedTapAction.OPEN_CHAT_ROOM,
        FfiActivityFeedTapAction.OPEN_BROWSER,
        -> onOpenNotification(item)
        FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL -> onSelectNotification(item.id)
    }
}

/**
 * Single Activity Item Card using the same subject-first 2-line layout as collapsed groups (§3.4):
 * - Line 1: `<Work title>` + time
 * - Line 2: `<Real Space name>` (<= 40% width, NEVER generic `"Spaces"`) · `<reason or excerpt>`
 * - Only Invitations (`Accept` / `Decline`) and Phone compact ballot (`Submit`) have inline actions!
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NotificationCard(
    item: FfiAlkemioNotificationItem,
    reasonLine: String,
    isSelected: Boolean,
    avatarPath: String?,
    showInlineInviteActions: Boolean = false,
    isRespondingInvite: Boolean = false,
    onAcceptInvite: () -> Unit = {},
    onDeclineInvite: () -> Unit = {},
    inlinePollPost: FfiPostItem? = null,
    inlinePollDraft: Set<String>? = null,
    isSubmittingPoll: Boolean = false,
    onTogglePollOption: (String) -> Unit = {},
    onSubmitPollVote: () -> Unit = {},
    onToggleRead: () -> Unit = {},
    onClick: () -> Unit,
    onDoubleClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isSelected) colors.surfaceSelected else colors.surfaceCanvas
    val cardBorder = if (isSelected) colors.accent else colors.separator
    val secondaryInk = if (isSelected) colors.textPrimary else colors.textSecondary
    val subjectTitle = item.documentTarget?.title?.takeIf { it.isNotBlank() } ?: item.title
    val spaceName = item.targetSpaceName?.trim()?.takeIf { it.isNotEmpty() && !it.equals("Spaces", ignoreCase = true) }
    var showContextMenu by remember { mutableStateOf(false) }

    Box(modifier = Modifier.fillMaxWidth()) {
    Row(
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(cardBg)
            .border(1.dp, cardBorder, cardShape)
            .semantics { selected = isSelected }
            .combinedClickable(
                onClick = onClick,
                onDoubleClick = onDoubleClick,
                onLongClick = { showContextMenu = true },
            )
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Box {
            ClarityAvatar(
                monogram = item.actorAvatarMonogram,
                colorIndex = item.actorAvatarColorIndex,
                size = 34.dp,
                localImagePath = avatarPath,
                presenceBorderColor = cardBg,
            )
            if (!item.isRead) {
                Box(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .offset(x = (-1).dp, y = (-1).dp)
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(colors.accent),
                )
            }
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier.weight(1f),
        ) {
            // Line 1: `<Work title>` + timestamp
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = subjectTitle,
                    style = type.rowTitle.copy(
                        fontWeight = if (item.isRead) FontWeight.Medium else FontWeight.SemiBold,
                    ),
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = formatCompactTimestamp(item.createdAtMs),
                    style = type.badge,
                    color = secondaryInk,
                    maxLines = 1,
                )
            }

            // Line 2: `<Real Space name>` · `<reason or excerpt>` flowing cleanly across up to 2 lines
            val clampedSpace = spaceName?.let { name ->
                if (name.length > 22) name.take(21).trimEnd() + "…" else name
            }
            if (clampedSpace != null || reasonLine.isNotBlank()) {
                Text(
                    text = buildAnnotatedString {
                        if (clampedSpace != null) {
                            withStyle(
                                SpanStyle(
                                    color = if (isSelected) colors.textPrimary else colors.accentText,
                                    fontWeight = FontWeight.SemiBold,
                                ),
                            ) {
                                append(clampedSpace)
                            }
                            if (reasonLine.isNotBlank()) {
                                withStyle(SpanStyle(color = secondaryInk)) {
                                    append(" · ")
                                }
                            }
                        }
                        withStyle(SpanStyle(color = secondaryInk)) {
                            append(reasonLine)
                        }
                    },
                    style = type.secondary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            if (showInlineInviteActions) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(top = 4.dp),
                ) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable(enabled = !isRespondingInvite, onClick = onAcceptInvite),
                    ) {
                        Text(
                            text = ClarityStrings.activityAcceptInvite,
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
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
                            .clickable(enabled = !isRespondingInvite, onClick = onDeclineInvite),
                    ) {
                        Text(
                            text = ClarityStrings.activityDeclineInvite,
                            style = type.badge.copy(fontWeight = FontWeight.Medium),
                            color = colors.textPrimary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(horizontal = 14.dp, vertical = 7.dp),
                        )
                    }
                }
            }

            if (inlinePollPost?.poll != null) {
                Spacer(Modifier.height(4.dp))
                PollCardModule(
                    poll = inlinePollPost.poll!!,
                    draftSelection = inlinePollDraft,
                    isSubmitting = isSubmittingPoll,
                    canVote = inlinePollPost.can.vote,
                    compact = true,
                    onToggleOption = onTogglePollOption,
                    onSubmit = onSubmitPollVote,
                )
            }
        }
    }

    DropdownMenu(
        expanded = showContextMenu,
        onDismissRequest = { showContextMenu = false },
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
                    tint = colors.accentText,
                )
            },
            onClick = {
                showContextMenu = false
                onToggleRead()
            },
        )
    }
    }
}
