package io.alkem.messenger.ui.activity

import android.content.Intent
import android.net.Uri
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.design.ClarityAvatar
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
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget

enum class ActivityFeedFilter {
    All,
    Unread,
}

@Composable
fun ActivityFeedScreen(
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onRefresh: () -> Unit,
    onLoadMore: () -> Unit,
    onMarkRead: (String) -> Unit,
    onMarkAllRead: () -> Unit,
    onOpenDocument: (FfiNotificationDocumentTarget) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    var filter by rememberSaveable { mutableStateOf(ActivityFeedFilter.All) }

    val displayedItems = when (filter) {
        ActivityFeedFilter.All -> uiState.alkemioNotifications
        ActivityFeedFilter.Unread -> uiState.alkemioNotifications.filter { !it.isRead }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceSidebar),
    ) {
        // Locked-in mobile header: "Alkemio Activity" + Mark all read
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
        ) {
            Text(
                text = "Alkemio Activity",
                style = if (showCloseButton) type.title else type.display,
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (uiState.alkemioNotificationsUnreadCount > 0u) {
                TextButton(onClick = onMarkAllRead) {
                    Text(
                        text = ClarityStrings.feedMarkAllRead,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accent,
                    )
                }
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(34.dp)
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

        // Filter Bar (All / Unread + Refresh)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp),
        ) {
            ActivityFilterChip(
                label = ClarityStrings.feedTabAll,
                isSelected = filter == ActivityFeedFilter.All,
                badgeCount = 0,
                onClick = { filter = ActivityFeedFilter.All },
            )
            ActivityFilterChip(
                label = ClarityStrings.feedTabUnread,
                isSelected = filter == ActivityFeedFilter.Unread,
                badgeCount = uiState.alkemioNotificationsUnreadCount.toInt(),
                onClick = { filter = ActivityFeedFilter.Unread },
            )
            Spacer(Modifier.weight(1f))
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(34.dp)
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
                    items(items = displayedItems, key = { it.id }) { item ->
                        NotificationCard(
                            item = item,
                            avatarPath = item.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
                            onClick = {
                                onMarkRead(item.id)
                                val docTarget = item.documentTarget
                                if (docTarget != null && docTarget.kind == DocumentKind.MEMO) {
                                    onOpenDocument(docTarget)
                                    return@NotificationCard
                                }
                                // Whiteboards fall back to browser until WP-COLLAB-2 lands native viewer.
                                val url = (docTarget?.url ?: item.browserUrl)?.trim()
                                if (!url.isNullOrEmpty() &&
                                    (url.startsWith("https://", ignoreCase = true) ||
                                        url.startsWith("http://", ignoreCase = true))
                                ) {
                                    runCatching {
                                        CustomTabsIntent.Builder().build()
                                            .launchUrl(context, Uri.parse(url))
                                    }.onFailure {
                                        runCatching {
                                            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                                        }
                                    }
                                }
                            },
                        )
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
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier
            .clip(CircleShape)
            .background(if (isSelected) colors.surfaceSelected else colors.surfaceRaised)
            .border(
                width = 1.dp,
                color = if (isSelected) colors.accent.copy(alpha = 0.4f) else colors.separator,
                shape = CircleShape,
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp),
    ) {
        Text(
            text = label,
            style = type.caption.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (isSelected) colors.accent else colors.textSecondary,
        )
        if (badgeCount > 0) {
            ClarityCountBadge(count = badgeCount, isMuted = false)
        }
    }
}

@Composable
private fun NotificationCard(
    item: FfiAlkemioNotificationItem,
    avatarPath: String?,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Row(
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
            .clickable(onClick = onClick)
            .padding(12.dp),
    ) {
        Box {
            ClarityAvatar(
                monogram = item.actorAvatarMonogram,
                colorIndex = item.actorAvatarColorIndex,
                size = 38.dp,
                localImagePath = avatarPath,
                presenceBorderColor = colors.surfaceCanvas,
            )
            if (!item.isRead) {
                Box(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .offset(x = (-2).dp, y = (-2).dp)
                        .size(9.dp)
                        .clip(CircleShape)
                        .background(colors.accent)
                        .border(1.5.dp, colors.surfaceCanvas, CircleShape),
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
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = formatCompactTimestamp(item.createdAtMs),
                    style = type.badge,
                    color = colors.textSecondary,
                    maxLines = 1,
                )
            }

            if (item.body.isNotBlank()) {
                Text(
                    text = item.body,
                    style = type.secondary,
                    color = colors.textSecondary,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            val docTarget = item.documentTarget
            if (docTarget != null) {
                Spacer(Modifier.height(4.dp))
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
                        icon = if (docTarget.kind == DocumentKind.WHITEBOARD) {
                            ClarityIcon.DocWhiteboard
                        } else {
                            ClarityIcon.DocMemo
                        },
                        size = 12.dp,
                        tint = colors.accent,
                    )
                    Text(
                        text = if (docTarget.kind == DocumentKind.WHITEBOARD) {
                            ClarityStrings.feedOpenWhiteboard
                        } else {
                            ClarityStrings.feedOpenMemo
                        },
                        style = type.badge,
                        color = colors.accent,
                    )
                }
            } else if (!item.browserUrl.isNullOrBlank()) {
                Spacer(Modifier.height(2.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.MessageExternalLink,
                        size = 12.dp,
                        tint = colors.accent,
                    )
                    Text(
                        text = ClarityStrings.feedOpenInBrowser,
                        style = type.badge,
                        color = colors.accent,
                    )
                }
            }
        }
    }
}
