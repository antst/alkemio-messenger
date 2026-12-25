package io.alkem.messenger.ui.spaces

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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.formatMembersCount
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.FfiContinueWorkingItem
import uniffi.alkemio_ffi.FfiSpaceSummary
import uniffi.alkemio_ffi.FfiWorkObjectKind

/**
 * Personal Spaces Switcher (zero Space homepage — a Space is a lens/scope over work).
 *
 * Three focused sections:
 * 1. `Continue working` (`listContinueWorking`)
 * 2. `Pinned` (`pinSpace`, local-only fast lens chips)
 * 3. `All my Spaces` (instant cache paint via `cachedSpaces`, refreshed via `listMySpaces`)
 */
@Composable
fun SpacesSwitcherScreen(
    uiState: AlkemioUiState,
    onRefresh: () -> Unit,
    onSelectSpace: (String) -> Unit,
    onTogglePinSpace: (String) -> Unit,
    onOpenContinueWorking: (FfiContinueWorkingItem) -> Unit,
    onOpenSearch: () -> Unit = {},
    onOpenForum: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val pinned = uiState.pinnedSpaces

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        // Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 14.dp),
        ) {
            ClarityIconView(
                icon = ClarityIcon.NavSpaces,
                size = 20.dp,
                tint = colors.accent,
            )
            Text(
                text = ClarityStrings.spacesTitle,
                style = type.title,
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (uiState.isLoadingSpaces) {
                CircularProgressIndicator(
                    modifier = Modifier.size(16.dp),
                    strokeWidth = 2.dp,
                    color = colors.accent,
                )
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onOpenSearch)
                    .semantics { contentDescription = ClarityStrings.inspectorSearch },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionSearch,
                    size = 18.dp,
                    tint = colors.textSecondary,
                )
            }
        }

        HorizontalDivider(color = colors.separator)

        when {
            !uiState.spacesError.isNullOrBlank() && uiState.spaces.isEmpty() -> {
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
                            text = uiState.spacesError,
                            style = type.secondary,
                            color = colors.textSecondary,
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
            uiState.isLoadingSpaces && uiState.spaces.isEmpty() && uiState.continueWorkingItems.isEmpty() -> {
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
            else -> {
                LazyColumn(
                    contentPadding = PaddingValues(ClaritySpace.s16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    // Section 1: Continue working
                    if (uiState.continueWorkingItems.isNotEmpty()) {
                        item(key = "section-continue-working") {
                            SwitcherSectionHeader(title = ClarityStrings.spacesContinueWorking)
                        }
                        items(
                            items = uiState.continueWorkingItems,
                            key = { "cw-${it.kind.name}-${it.objectId}" },
                        ) { item ->
                            ContinueWorkingRow(
                                item = item,
                                onClick = { onOpenContinueWorking(item) },
                            )
                        }
                        item(key = "spacer-after-cw") { Spacer(Modifier.height(6.dp)) }
                    }

                    // Quiet Platform Forum entry when readable (`getPlatformForum`, WP-M7-2b)
                    val forum = uiState.platformForum?.takeIf { it.canRead }
                    if (forum != null) {
                        item(key = "section-forum-entry") {
                            val shape = RoundedCornerShape(ClarityRadius.r10.dp)
                            val activeCats = forum.categories.count { !it.archived }
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(shape)
                                    .background(colors.surfaceRaised)
                                    .border(1.dp, colors.separator, shape)
                                    .clickable(onClick = onOpenForum)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                            ) {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .size(36.dp)
                                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                        .background(colors.surfaceSelected),
                                ) {
                                    ClarityIconView(
                                        icon = ClarityIcon.SpacesDiscussion,
                                        size = 18.dp,
                                        tint = colors.accentText,
                                    )
                                }
                                Column(
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                    modifier = Modifier.weight(1f),
                                ) {
                                    Text(
                                        text = ClarityStrings.spacesForumTitle,
                                        style = type.rowTitle,
                                        color = colors.textPrimary,
                                    )
                                    Text(
                                        text = "$activeCats ${if (activeCats == 1) "category" else "categories"}",
                                        style = type.caption,
                                        color = colors.textSecondary,
                                    )
                                }
                                ClarityIconView(
                                    icon = ClarityIcon.ActionChevronRight,
                                    size = 16.dp,
                                    tint = colors.textTertiary,
                                )
                            }
                        }
                    }

                    // Section 2: Pinned Spaces (local lens pins)
                    if (pinned.isNotEmpty()) {
                        item(key = "section-pinned") {
                            SwitcherSectionHeader(title = ClarityStrings.spacesPinned)
                        }
                        items(items = pinned, key = { "pinned-${it.id}" }) { space ->
                            SpaceSwitcherRow(
                                space = space,
                                isSelected = uiState.activeSpaceLensId == space.id,
                                onClick = { onSelectSpace(space.id) },
                                onTogglePin = { onTogglePinSpace(space.id) },
                            )
                        }
                        item(key = "spacer-after-pinned") { Spacer(Modifier.height(6.dp)) }
                    }

                    // Section 3: Other Spaces (deduplicated against Pinned) or All my Spaces when there are no pins (§3.5)
                    val remainingSpaces = if (pinned.isNotEmpty()) {
                        uiState.spaces.filterNot { it.isPinnedLocal }
                    } else {
                        uiState.spaces
                    }
                    if (remainingSpaces.isNotEmpty() || pinned.isEmpty()) {
                        item(key = "section-all-spaces") {
                            SwitcherSectionHeader(
                                title = if (pinned.isNotEmpty()) {
                                    ClarityStrings.spacesOtherSpaces
                                } else {
                                    ClarityStrings.spacesAllMySpaces
                                },
                            )
                        }
                        if (remainingSpaces.isEmpty()) {
                            item(key = "spaces-empty") {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 28.dp),
                                ) {
                                    Text(
                                        text = ClarityStrings.spacesEmptyList,
                                        style = type.secondary,
                                        color = colors.textSecondary,
                                    )
                                }
                            }
                        } else {
                            items(items = remainingSpaces, key = { "all-${it.id}" }) { space ->
                                SpaceSwitcherRow(
                                    space = space,
                                    isSelected = uiState.activeSpaceLensId == space.id,
                                    onClick = { onSelectSpace(space.id) },
                                    onTogglePin = { onTogglePinSpace(space.id) },
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SwitcherSectionHeader(title: String) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Text(
        text = title.uppercase(),
        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
        color = colors.textSecondary,
        modifier = Modifier.padding(top = 4.dp, bottom = 2.dp),
    )
}

@Composable
private fun ContinueWorkingRow(
    item: FfiContinueWorkingItem,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val icon = when (item.kind) {
        FfiWorkObjectKind.SPACE -> ClarityIcon.NavSpaces
        FfiWorkObjectKind.POST -> ClarityIcon.SpacesOutline
        FfiWorkObjectKind.RESPONSE -> ClarityIcon.SpacesDiscussion
        FfiWorkObjectKind.MEMO -> ClarityIcon.DocMemo
        FfiWorkObjectKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
        FfiWorkObjectKind.OFFICE_DOC -> ClarityIcon.DocOfficeText
        FfiWorkObjectKind.PDF -> ClarityIcon.ComposerFile
    }
    val kindLabel = when (item.kind) {
        FfiWorkObjectKind.SPACE -> ClarityStrings.spacesTitle
        FfiWorkObjectKind.POST -> ClarityStrings.spacesScopePosts
        FfiWorkObjectKind.RESPONSE -> ClarityStrings.spacesResponses
        FfiWorkObjectKind.MEMO -> ClarityStrings.feedKindMemo
        FfiWorkObjectKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
        FfiWorkObjectKind.OFFICE_DOC -> ClarityStrings.officeTypeText
        FfiWorkObjectKind.PDF -> ClarityStrings.pdfKindLabel
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .background(colors.surfaceSelected),
        ) {
            ClarityIconView(
                icon = icon,
                size = 18.dp,
                tint = colors.accent,
            )
        }
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = item.title,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                if (item.isLocalDraft) {
                    Text(
                        text = ClarityStrings.spacesDraftBadge,
                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accentText,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceSelected)
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                }
            }
            val subtitle = buildList {
                add(kindLabel)
                item.spaceTitle?.takeIf { it.isNotBlank() && it != item.title }?.let { add(it) }
            }.joinToString(" · ")
            Text(
                text = subtitle,
                style = type.caption,
                color = colors.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        ClarityIconView(
            icon = ClarityIcon.ActionChevronRight,
            size = 16.dp,
            tint = colors.textTertiary,
        )
    }
}

@Composable
private fun SpaceSwitcherRow(
    space: FfiSpaceSummary,
    isSelected: Boolean,
    onClick: () -> Unit,
    onTogglePin: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(if (isSelected) colors.surfaceSelected else colors.surfaceRaised)
            .border(
                width = 1.dp,
                color = if (isSelected) colors.accent else colors.separator,
                shape = shape,
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        ClarityAvatar(
            monogram = space.avatarMonogram,
            colorIndex = space.avatarColorIndex,
            size = 38.dp,
            presenceBorderColor = if (isSelected) colors.surfaceSelected else colors.surfaceRaised,
        )
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            if (!space.parentTitle.isNullOrBlank()) {
                Text(
                    text = space.parentTitle!!,
                    style = type.badge,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = space.displayName,
                style = type.rowTitle,
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val meta = buildList {
                space.currentStageName?.takeIf { it.isNotBlank() }?.let { add(it) }
                space.memberCount?.let { count -> add(formatMembersCount(count)) }
            }.joinToString(" · ")
            if (meta.isNotEmpty()) {
                Text(
                    text = meta,
                    style = type.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Spacer(Modifier.width(4.dp))
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(48.dp)
                .clip(CircleShape)
                .clickable(onClick = onTogglePin)
                .semantics {
                    contentDescription = if (space.isPinnedLocal) {
                        ClarityStrings.spacesUnpin
                    } else {
                        ClarityStrings.spacesPin
                    }
                },
        ) {
            ClarityIconView(
                icon = if (space.isPinnedLocal) ClarityIcon.ActionPin else ClarityIcon.ActionUnpin,
                size = 16.dp,
                tint = if (space.isPinnedLocal) colors.accent else colors.textTertiary,
            )
        }
    }
}
