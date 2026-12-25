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
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.ActivityBriefingGroupView
import io.alkem.messenger.core.ActivityFeedFilter
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.formatActivityGroupSummary
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.ui.spaces.PollCardModule
import io.alkem.messenger.design.ClarityCountBadge
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatCompactTimestamp
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiPostItem

/**
 * ADR-0016 Activity List Pane:
 * - Filter chips: `All`, `Unread`, `Mentions`, `Invitations` + `"Mark all read"` + Refresh.
 * - Trailing open-type glyph per row (pop-out Memo / Whiteboard / Chat / Browser) + selected row
 *   highlight on tablet.
 * - Tablet (`isCompact == false`): single tap selects into Column 3 (1s dwell mark-read);
 *   double-tap opens target immediately & marks read.
 * - Phone (`isCompact == true`): tapping a Chat or Memo/Whiteboard opens directly (marking read
 *   immediately); tapping other notification types pushes the full-screen [ActivityDetailCanvas].
 */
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
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    onMarkAllRead: () -> Unit,
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit = { _, _, _ -> },
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
    onStartQueue: () -> Unit = {},
    onToggleGroupExpanded: (groupId: String) -> Unit = {},
    onMarkGroupRead: (itemIds: List<String>) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val displayedItems = uiState.filteredAlkemioNotifications
    val briefing = uiState.activityBriefing

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceSidebar),
    ) {
        // Header: 56 dp height matching Chats header — Activity + Mark all read + Refresh
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier
                .fillMaxWidth()
                .height(56.dp)
                .padding(start = ClaritySpace.s16.dp, end = 6.dp),
        ) {
            Text(
                text = ClarityStrings.navActivity,
                style = if (isCompact) type.display else type.title,
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (uiState.alkemioNotificationsUnreadCount > 0u) {
                TextButton(
                    onClick = onMarkAllRead,
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                ) {
                    Text(
                        text = ClarityStrings.feedMarkAllRead,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accentText,
                        maxLines = 1,
                    )
                }
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .minimumInteractiveComponentSize()
                    .clip(CircleShape)
                    .clickable(onClick = onRefresh),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.StatusRefresh,
                    size = 16.dp,
                    tint = colors.textSecondary,
                    contentDescription = "Refresh",
                )
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .minimumInteractiveComponentSize()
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

        // Filter Chips Bar: uniform 32 dp equal-height chips vertically centered
        LazyRow(
            contentPadding = PaddingValues(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            item(key = "filter-all") {
                ActivityFilterChip(
                    label = ClarityStrings.feedTabAll,
                    isSelected = uiState.activityFilter == ActivityFeedFilter.All,
                    badgeCount = 0,
                    onClick = { onSelectFilter(ActivityFeedFilter.All) },
                )
            }
            item(key = "filter-unread") {
                ActivityFilterChip(
                    label = ClarityStrings.feedTabUnread,
                    isSelected = uiState.activityFilter == ActivityFeedFilter.Unread,
                    badgeCount = uiState.alkemioNotificationsUnreadCount.toInt(),
                    onClick = { onSelectFilter(ActivityFeedFilter.Unread) },
                )
            }
            item(key = "filter-mentions") {
                ActivityFilterChip(
                    label = ClarityStrings.feedTabMentions,
                    isSelected = uiState.activityFilter == ActivityFeedFilter.Mentions,
                    badgeCount = 0,
                    onClick = { onSelectFilter(ActivityFeedFilter.Mentions) },
                )
            }
            item(key = "filter-invitations") {
                ActivityFilterChip(
                    label = ClarityStrings.feedTabInvitations,
                    isSelected = uiState.activityFilter == ActivityFeedFilter.Invitations,
                    badgeCount = 0,
                    onClick = { onSelectFilter(ActivityFeedFilter.Invitations) },
                )
            }
        }

        HorizontalDivider(color = colors.separator)

        // Feed Body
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
                        ClarityIconView(
                            icon = ClarityIcon.StatusAlert,
                            size = 24.dp,
                            tint = colors.warning,
                        )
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
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.fillMaxSize(),
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(24.dp),
                        strokeWidth = 2.dp,
                        color = colors.accent,
                    )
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
                        ClarityIconView(
                            icon = ClarityIcon.NavActivity,
                            size = 28.dp,
                            tint = colors.textTertiary,
                        )
                        Text(
                            text = ClarityStrings.feedEmptyTitle,
                            style = type.rowTitle,
                            color = colors.textPrimary,
                        )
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
                    contentPadding = PaddingValues(ClaritySpace.s12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    if (briefing.needsYouGroups.isNotEmpty()) {
                        item(key = "section-needs-you") {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 4.dp, vertical = 2.dp),
                            ) {
                                Text(
                                    text = ClarityStrings.activityNeedsYou.uppercase(),
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.accentText,
                                    modifier = Modifier.weight(1f),
                                )
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                        .clickable(onClick = onStartQueue),
                                ) {
                                    Text(
                                        text = "${ClarityStrings.activityQueueNext} (${briefing.needsYou.size})",
                                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                        color = colors.textOnAccent,
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(colors.accent)
                                            .padding(horizontal = 12.dp, vertical = 6.dp),
                                    )
                                }
                            }
                        }
                        items(items = briefing.needsYouGroups, key = { "ny-${it.groupId}" }) { groupView ->
                            BriefingGroupOrRow(
                                groupView = groupView,
                                uiState = uiState,
                                isCompact = isCompact,
                                allowInlinePoll = true,
                                resolveChatRoomId = resolveChatRoomId,
                                onSelectNotification = onSelectNotification,
                                onOpenNotification = onOpenNotification,
                                onRespondInvitation = onRespondInvitation,
                                onTogglePollOption = onTogglePollOption,
                                onSubmitPollVote = onSubmitPollVote,
                                onToggleGroupExpanded = onToggleGroupExpanded,
                                onMarkGroupRead = onMarkGroupRead,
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
                                resolveChatRoomId = resolveChatRoomId,
                                onSelectNotification = onSelectNotification,
                                onOpenNotification = onOpenNotification,
                                onRespondInvitation = onRespondInvitation,
                                onToggleGroupExpanded = onToggleGroupExpanded,
                                onMarkGroupRead = onMarkGroupRead,
                            )
                        }
                    }

                    // Calm finite divider: `✓ That's everything`
                    item(key = "divider-all-caught-up") {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 8.dp, horizontal = 4.dp),
                        ) {
                            HorizontalDivider(
                                color = colors.separator,
                                modifier = Modifier.weight(1f),
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(colors.surfaceRaised)
                                    .border(1.dp, colors.separator, CircleShape)
                                    .padding(horizontal = 10.dp, vertical = 4.dp),
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.ActionCheck,
                                    size = 12.dp,
                                    tint = colors.success,
                                )
                                Text(
                                    text = ClarityStrings.activityAllCaughtUp,
                                    style = type.badge.copy(fontWeight = FontWeight.Medium),
                                    color = colors.textSecondary,
                                )
                            }
                            HorizontalDivider(
                                color = colors.separator,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }

                    if (briefing.stillOpenGroups.isNotEmpty()) {
                        item(key = "section-still-open") {
                            BriefingSectionLabel(label = ClarityStrings.activityStillOpen)
                        }
                        items(items = briefing.stillOpenGroups, key = { "so-${it.groupId}" }) { groupView ->
                            BriefingGroupOrRow(
                                groupView = groupView,
                                uiState = uiState,
                                isCompact = isCompact,
                                resolveChatRoomId = resolveChatRoomId,
                                onSelectNotification = onSelectNotification,
                                onOpenNotification = onOpenNotification,
                                onRespondInvitation = onRespondInvitation,
                                onToggleGroupExpanded = onToggleGroupExpanded,
                                onMarkGroupRead = onMarkGroupRead,
                            )
                        }
                    }

                    if (briefing.earlierGroups.isNotEmpty()) {
                        item(key = "section-earlier") {
                            BriefingSectionLabel(label = ClarityStrings.activityEarlier)
                        }
                        items(items = briefing.earlierGroups, key = { "ea-${it.groupId}" }) { groupView ->
                            BriefingGroupOrRow(
                                groupView = groupView,
                                uiState = uiState,
                                isCompact = isCompact,
                                resolveChatRoomId = resolveChatRoomId,
                                onSelectNotification = onSelectNotification,
                                onOpenNotification = onOpenNotification,
                                onRespondInvitation = onRespondInvitation,
                                onToggleGroupExpanded = onToggleGroupExpanded,
                                onMarkGroupRead = onMarkGroupRead,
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
                                        color = colors.accent,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ActivityFilterChip(
    label: String,
    isSelected: Boolean,
    badgeCount: Int,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .semantics { selected = isSelected }
            .clickable(onClick = onClick),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .height(34.dp)
                .clip(CircleShape)
                .background(if (isSelected) colors.surfaceSelected else colors.surfaceRaised)
                .border(
                    width = 1.dp,
                    color = if (isSelected) colors.accent.copy(alpha = 0.55f) else colors.separator,
                    shape = CircleShape,
                )
                .padding(horizontal = 10.dp),
        ) {
            Text(
                text = label,
                style = type.caption.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium),
                // High-contrast textPrimary on surfaceSelected (>= 7.9:1 Dark, >= 12.4:1 Light)
                color = if (isSelected) colors.textPrimary else colors.textSecondary,
                maxLines = 1,
            )
            if (badgeCount > 0) {
                ClarityCountBadge(count = badgeCount, isMuted = false)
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
        modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp),
    )
}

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
) {
    if (!groupView.isGrouped) {
        BriefingNotificationRow(
            item = groupView.primaryItem,
            uiState = uiState,
            isCompact = isCompact,
            allowInlinePoll = allowInlinePoll,
            resolveChatRoomId = resolveChatRoomId,
            onSelectNotification = onSelectNotification,
            onOpenNotification = onOpenNotification,
            onRespondInvitation = onRespondInvitation,
            onTogglePollOption = onTogglePollOption,
            onSubmitPollVote = onSubmitPollVote,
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

    Column(modifier = Modifier.fillMaxWidth()) {
        // Main grouped stacked card
        Column(
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .clip(cardShape)
                .background(cardBg)
                .border(1.dp, cardBorder, cardShape)
                .clickable { onToggleGroupExpanded(groupView.groupId) }
                .padding(12.dp),
        ) {
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                // Overlapped actor avatar stack (up to 3 actors with crisp separation rings) + unread dot
                Box {
                    Row(horizontalArrangement = Arrangement.spacedBy((-8).dp)) {
                        val distinctItems = groupView.items.distinctBy { it.actorName ?: it.id }.take(3)
                        distinctItems.forEach { member ->
                            Box(
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .border(1.5.dp, cardBg, CircleShape)
                                    .padding(1.dp),
                            ) {
                                ClarityAvatar(
                                    monogram = member.actorAvatarMonogram,
                                    colorIndex = member.actorAvatarColorIndex,
                                    size = 32.dp,
                                    localImagePath = member.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
                                    presenceBorderColor = cardBg,
                                )
                            }
                        }
                    }
                    if (group.unreadCount > 0u) {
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
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = formatActivityGroupSummary(group),
                            style = type.rowTitle.copy(
                                fontWeight = if (group.unreadCount > 0u) FontWeight.SemiBold else FontWeight.Medium,
                            ),
                            color = colors.textPrimary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            text = formatCompactTimestamp(group.latestCreatedAtMs),
                            style = type.badge,
                            color = colors.textSecondary,
                            maxLines = 1,
                        )
                    }
                    if (primary.body.isNotBlank()) {
                        Text(
                            text = primary.body,
                            style = type.secondary,
                            color = colors.textSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }

            // Expand / Collapse + Single Mark-All-Read controls (both >= 48 dp touch targets)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Box(
                    contentAlignment = Alignment.CenterStart,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable { onToggleGroupExpanded(groupView.groupId) },
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        ClarityIconView(
                            icon = if (isExpanded) ClarityIcon.ActionChevronDown else ClarityIcon.ActionChevronRight,
                            size = 13.dp,
                            tint = colors.accentText,
                        )
                        Text(
                            text = if (isExpanded) {
                                ClarityStrings.activityGroupCollapse
                            } else {
                                ClarityStrings.activityGroupExpand.replace("{count}", group.totalCount.toString())
                            },
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accentText,
                        )
                    }
                }

                Spacer(Modifier.weight(1f))

                if (group.unreadCount > 0u) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onMarkGroupRead(group.itemIds) },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.ActionCheck,
                                size = 12.dp,
                                tint = colors.accentText,
                            )
                            Text(
                                text = ClarityStrings.feedMarkRead,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                            )
                        }
                    }
                }
            }

            if (isExpanded) {
                HorizontalDivider(color = colors.separator)
                Column(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(top = 4.dp),
                ) {
                    groupView.items.forEach { child ->
                        BriefingNotificationRow(
                            item = child,
                            uiState = uiState,
                            isCompact = isCompact,
                            allowInlinePoll = false,
                            resolveChatRoomId = resolveChatRoomId,
                            onSelectNotification = onSelectNotification,
                            onOpenNotification = onOpenNotification,
                            onRespondInvitation = onRespondInvitation,
                        )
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
    item: FfiAlkemioNotificationItem,
    uiState: AlkemioUiState,
    isCompact: Boolean,
    allowInlinePoll: Boolean = false,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onSelectNotification: (String) -> Unit,
    onOpenNotification: (FfiAlkemioNotificationItem) -> Unit,
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit,
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
) {
    val chatRoomId = resolveChatRoomId(item)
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
        isSelected = isSelectedRow,
        hasChatTarget = chatRoomId != null,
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
        onClick = {
            if (isCompact) {
                if (item.documentTarget != null ||
                    chatRoomId != null ||
                    (!item.targetRoomId.isNullOrBlank() && !item.targetMessageId.isNullOrBlank())
                ) {
                    onOpenNotification(item)
                } else {
                    onSelectNotification(item.id)
                }
            } else {
                onSelectNotification(item.id)
            }
        },
        onDoubleClick = { onOpenNotification(item) },
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NotificationCard(
    item: FfiAlkemioNotificationItem,
    isSelected: Boolean,
    hasChatTarget: Boolean,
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
    onClick: () -> Unit,
    onDoubleClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isSelected) colors.surfaceSelected else colors.surfaceCanvas
    val cardBorder = if (isSelected) colors.accent else colors.separator
    // Keep WCAG-AA >= 4.5:1 across all text & icons on surfaceSelected
    val secondaryInk = if (isSelected) colors.textPrimary else colors.textSecondary

    val docTarget = item.documentTarget
    val hasCommentTarget = !item.targetRoomId.isNullOrBlank() && !item.targetMessageId.isNullOrBlank()
    val hasSpaceTarget = !item.targetSpaceId.isNullOrBlank()
    val trailingIcon = when {
        docTarget?.kind == DocumentKind.MEMO -> ClarityIcon.DocPopOut
        docTarget?.kind == DocumentKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
        docTarget?.kind == DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
        docTarget?.kind == DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
        docTarget?.kind == DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
        docTarget?.kind == DocumentKind.OFFICE_TEXT -> ClarityIcon.DocOfficeText
        docTarget?.kind == DocumentKind.PDF -> ClarityIcon.ComposerFile
        hasCommentTarget -> ClarityIcon.SpacesDiscussion
        hasChatTarget -> ClarityIcon.NavChats
        hasSpaceTarget -> ClarityIcon.NavSpaces
        !item.browserUrl.isNullOrBlank() -> ClarityIcon.MessageExternalLink
        else -> null
    }
    val trailingTint = when {
        isSelected -> colors.textPrimary
        docTarget != null || hasChatTarget || hasCommentTarget || hasSpaceTarget -> colors.accent
        else -> colors.textSecondary
    }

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
            )
            .padding(12.dp),
    ) {
        Box {
            ClarityAvatar(
                monogram = item.actorAvatarMonogram,
                colorIndex = item.actorAvatarColorIndex,
                size = 38.dp,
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
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = item.title,
                    style = type.rowTitle.copy(
                        fontWeight = if (item.isRead) FontWeight.Medium else FontWeight.SemiBold,
                    ),
                    color = colors.textPrimary,
                    maxLines = 2,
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

            if (item.body.isNotBlank()) {
                Text(
                    text = item.body,
                    style = type.secondary,
                    color = secondaryInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 3.dp),
            ) {
                val label = when {
                    docTarget?.kind == DocumentKind.MEMO -> ClarityStrings.feedKindMemo
                    docTarget?.kind == DocumentKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
                    docTarget?.kind == DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
                    docTarget?.kind == DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
                    docTarget?.kind == DocumentKind.OFFICE_DRAWING -> ClarityStrings.officeTypeDrawing
                    docTarget?.kind == DocumentKind.OFFICE_TEXT -> ClarityStrings.officeTypeText
                    docTarget?.kind == DocumentKind.PDF -> ClarityStrings.pdfKindLabel
                    hasCommentTarget -> ClarityStrings.spacesComments
                    hasChatTarget -> ClarityStrings.feedOpenChat
                    hasSpaceTarget -> ClarityStrings.spacesTitle
                    else -> notificationKindLabel(item)
                }
                Text(
                    text = label,
                    style = type.badge.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium),
                    color = when {
                        isSelected -> colors.textPrimary
                        docTarget != null || hasChatTarget || hasCommentTarget || hasSpaceTarget -> colors.accent
                        else -> colors.textSecondary
                    },
                    maxLines = 1,
                    modifier = Modifier.weight(1f),
                )
                if (trailingIcon != null) {
                    ClarityIconView(
                        icon = trailingIcon,
                        size = 14.dp,
                        tint = trailingTint,
                    )
                }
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
                Spacer(Modifier.height(6.dp))
                PollCardModule(
                    poll = inlinePollPost.poll!!,
                    draftSelection = inlinePollDraft,
                    isSubmitting = isSubmittingPoll,
                    canVote = inlinePollPost.can.vote,
                    onToggleOption = onTogglePollOption,
                    onSubmit = onSubmitPollVote,
                )
            }
        }
    }
}
