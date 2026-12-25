package io.alkem.messenger.ui.spaces

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatDatePill
import io.alkem.messenger.ui.timeline.LinkifiedText
import uniffi.alkemio_ffi.FfiForumCategoryView
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiTimelineItem

/**
 * Calm Platform Forum workspace (`getPlatformForum`, `WP-M7-2b`):
 * - Reuses the compact 2-line Working List + Post Reader + Discussion pattern.
 * - Explicit Back control on both Phone & Tablet returning to Spaces Switcher.
 * - Creates a new Forum discussion when `category.canCreatePost` is true.
 */
@Composable
fun PlatformForumScreen(
    uiState: AlkemioUiState,
    isCompact: Boolean,
    windowWidthDp: Int = if (isCompact) 393 else 1280,
    onBack: () -> Unit,
    onSelectCategory: (String) -> Unit,
    onOpenPost: (FfiPostItem) -> Unit,
    onClosePost: () -> Unit,
    onNewDiscussion: (FfiForumCategoryView) -> Unit,
    onReactToPost: (String, String) -> Unit,
    onOpenComments: (FfiPostItem) -> Unit,
    onCloseDiscussion: () -> Unit,
    onSetPhoneDiscussionSheetVisible: (Boolean) -> Unit,
    onDiscussionComposerChanged: (String) -> Unit,
    onClearDiscussionQuote: () -> Unit,
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    onToggleWatchRoom: (roomId: String, spaceId: String, title: String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val forum = uiState.platformForum
    val categories = forum?.categories?.filterNot { it.archived }.orEmpty()
    val activeCategory = uiState.activeForumCategory
    val posts = uiState.activeForumPosts
    val activePost = uiState.activeSpacePost
    val isLandscapeTablet = !isCompact && windowWidthDp >= 900
    val activeDiscussion = uiState.activeDiscussion?.takeIf {
        it.ownerTag != "updates" && it.ownerTag != "wopi" && it.ownerTag != "pdf"
    }

    Box(modifier = modifier.fillMaxSize().background(colors.surfaceCanvas)) {
        if (isCompact || !isLandscapeTablet) {
            Column(modifier = Modifier.fillMaxSize()) {
                if (activePost == null) {
                    ForumHeader(
                        canCreate = activeCategory?.canCreatePost == true,
                        onBack = onBack,
                        onNewDiscussion = { activeCategory?.let(onNewDiscussion) },
                    )
                    HorizontalDivider(color = colors.separator)
                    ForumCategoryListPane(
                        categories = categories,
                        activeCategory = activeCategory,
                        posts = posts,
                        selectedPostId = null,
                        isLoading = uiState.isLoadingForum,
                        onSelectCategory = onSelectCategory,
                        onOpenPost = onOpenPost,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                } else {
                    ReturnStrip(
                        title = activeCategory?.title ?: ClarityStrings.spacesForumTitle,
                        onClick = onClosePost,
                    )
                    ForumPostDetailPane(
                        post = activePost,
                        onReactToPost = { emoji -> onReactToPost(activePost.id, emoji) },
                        onOpenComments = { onOpenComments(activePost) },
                        onOpenLink = onOpenLink,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                }
            }
        } else {
            val displayPost = activePost ?: posts.firstOrNull()
            Row(modifier = Modifier.fillMaxSize()) {
                Column(
                    modifier = Modifier
                        .width(360.dp)
                        .fillMaxHeight()
                        .background(colors.surfaceSidebar),
                ) {
                    ForumHeader(
                        canCreate = activeCategory?.canCreatePost == true,
                        onBack = onBack,
                        onNewDiscussion = { activeCategory?.let(onNewDiscussion) },
                    )
                    HorizontalDivider(color = colors.separator)
                    ForumCategoryListPane(
                        categories = categories,
                        activeCategory = activeCategory,
                        posts = posts,
                        selectedPostId = displayPost?.id,
                        isLoading = uiState.isLoadingForum,
                        onSelectCategory = onSelectCategory,
                        onOpenPost = onOpenPost,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                }

                VerticalDivider(color = colors.separator)

                if (displayPost != null) {
                    ForumPostDetailPane(
                        post = displayPost,
                        onReactToPost = { emoji -> onReactToPost(displayPost.id, emoji) },
                        onOpenComments = { onOpenComments(displayPost) },
                        onOpenLink = onOpenLink,
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    )
                } else {
                    Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxHeight()) {
                        Text(
                            text = ClarityStrings.spacesForumEmpty,
                            style = type.secondary,
                            color = colors.textSecondary,
                        )
                    }
                }

                if (activeDiscussion != null) {
                    val forumSpaceId = forum?.id ?: displayPost?.spaceId.orEmpty()
                    VerticalDivider(color = colors.separator)
                    DiscussionPanel(
                        discussion = activeDiscussion,
                        mediaPathCache = uiState.mediaPathCache,
                        showHeader = true,
                        showCloseButton = true,
                        isWatched = activeDiscussion.roomId in uiState.watchedRoomIds,
                        isTogglingWatch = activeDiscussion.roomId in uiState.togglingWatchRoomIds,
                        onToggleWatch = if (forumSpaceId.isNotBlank()) {
                            { onToggleWatchRoom(activeDiscussion.roomId, forumSpaceId, activeDiscussion.title) }
                        } else {
                            null
                        },
                        onClose = onCloseDiscussion,
                        onOpenLink = onOpenLink,
                        onComposerTextChanged = onDiscussionComposerChanged,
                        onClearQuote = onClearDiscussionQuote,
                        onSend = onSendDiscussionMessage,
                        onToggleReaction = onToggleDiscussionReaction,
                        modifier = Modifier.width(340.dp).fillMaxHeight(),
                    )
                }
            }
        }

        if ((isCompact || !isLandscapeTablet) && uiState.showPhoneDiscussionSheet && activeDiscussion != null) {
            val forumSpaceId = forum?.id ?: uiState.activeSpacePost?.spaceId.orEmpty()
            PhoneDiscussionBottomSheet(
                discussion = activeDiscussion,
                mediaPathCache = uiState.mediaPathCache,
                initialDetentIndex = uiState.phoneDiscussionDetentIndex,
                isWatched = activeDiscussion.roomId in uiState.watchedRoomIds,
                isTogglingWatch = activeDiscussion.roomId in uiState.togglingWatchRoomIds,
                onToggleWatch = if (forumSpaceId.isNotBlank()) {
                    { onToggleWatchRoom(activeDiscussion.roomId, forumSpaceId, activeDiscussion.title) }
                } else {
                    null
                },
                onDismiss = { onSetPhoneDiscussionSheetVisible(false) },
                onOpenLink = onOpenLink,
                onComposerTextChanged = onDiscussionComposerChanged,
                onClearQuote = onClearDiscussionQuote,
                onSend = onSendDiscussionMessage,
                onToggleReaction = onToggleDiscussionReaction,
            )
        }
    }
}

@Composable
private fun ForumHeader(
    canCreate: Boolean,
    onBack: () -> Unit,
    onNewDiscussion: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier
            .fillMaxWidth()
            .height(52.dp)
            .padding(horizontal = 4.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(48.dp)
                .clip(CircleShape)
                .clickable(onClick = onBack)
                .semantics { contentDescription = ClarityStrings.spacesCmdJourneyBack },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionChevronLeft, size = 20.dp, tint = colors.accentText)
        }
        Text(
            text = ClarityStrings.spacesForumTitle,
            style = type.title,
            color = colors.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (canCreate) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                    .clickable(onClick = onNewDiscussion)
                    .semantics { contentDescription = ClarityStrings.spacesForumNewDiscussion },
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.accent)
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionPlus, size = 14.dp, tint = colors.textOnAccent)
                    Text(
                        text = ClarityStrings.spacesQuickCreate,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textOnAccent,
                    )
                }
            }
        }
    }
}

@Composable
private fun ForumCategoryListPane(
    categories: List<FfiForumCategoryView>,
    activeCategory: FfiForumCategoryView?,
    posts: List<FfiPostItem>,
    selectedPostId: String?,
    isLoading: Boolean,
    onSelectCategory: (String) -> Unit,
    onOpenPost: (FfiPostItem) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Column(modifier = modifier) {
        if (categories.isNotEmpty()) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = ClaritySpace.s12.dp, vertical = 2.dp),
            ) {
                categories.forEach { cat ->
                    val selected = cat.id == activeCategory?.id
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onSelectCategory(cat.id) },
                    ) {
                        Text(
                            text = cat.title,
                            style = type.caption.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium),
                            color = if (selected) colors.textOnAccent else colors.textPrimary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(if (selected) colors.accent else colors.surfaceRaised)
                                .border(1.dp, if (selected) colors.accent else colors.separator, CircleShape)
                                .padding(horizontal = 12.dp, vertical = 6.dp),
                        )
                    }
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        when {
            isLoading && posts.isEmpty() -> {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth()) {
                    CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp, color = colors.accent)
                }
            }
            posts.isEmpty() -> {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp)) {
                    Text(text = ClarityStrings.spacesForumEmpty, style = type.secondary, color = colors.textSecondary)
                }
            }
            else -> {
                LazyColumn(
                    contentPadding = PaddingValues(vertical = 4.dp),
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                ) {
                    items(items = posts, key = { "forum-${it.id}" }) { post ->
                        val selected = selectedPostId == post.id
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 64.dp, max = 72.dp)
                                .background(if (selected) colors.surfaceSelected else Color.Transparent)
                                .clickable { onOpenPost(post) }
                                .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.SpacesDiscussion,
                                size = 22.dp,
                                tint = if (selected) colors.accentText else colors.textSecondary,
                            )
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.weight(1f)) {
                                Text(
                                    text = post.title,
                                    style = type.rowTitle.copy(fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
                                    color = colors.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                val subtitle = buildList {
                                    post.author?.displayName?.let { add(it) }
                                    add(formatDatePill(post.updatedAtMs))
                                    post.room?.messageCount?.takeIf { it > 0u }?.let { add("${ClarityStrings.spacesComments} ($it)") }
                                }.joinToString(" · ")
                                Text(
                                    text = subtitle,
                                    style = type.secondary,
                                    color = if (selected) colors.textPrimary else colors.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        HorizontalDivider(color = colors.separator, modifier = Modifier.padding(start = 52.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun ForumPostDetailPane(
    post: FfiPostItem,
    onReactToPost: (String) -> Unit,
    onOpenComments: () -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val body = post.description?.takeIf { it.isNotBlank() } ?: post.tagline.orEmpty()

    Column(modifier = modifier.fillMaxSize()) {
        Box(
            contentAlignment = Alignment.TopCenter,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(ClaritySpace.s16.dp),
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .widthIn(max = ClarityLayout.textMeasure.dp)
                    .fillMaxWidth(),
            ) {
                Text(text = post.title, style = type.title, color = colors.textPrimary)
                post.author?.let { author ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        ClarityAvatar(
                            monogram = author.avatarMonogram,
                            colorIndex = author.avatarColorIndex,
                            size = 28.dp,
                            presenceBorderColor = colors.surfaceCanvas,
                        )
                        Text(
                            text = "${author.displayName} · ${formatDatePill(post.updatedAtMs)}",
                            style = type.caption,
                            color = colors.textSecondary,
                        )
                    }
                }
                if (body.isNotBlank()) {
                    LinkifiedText(
                        text = body,
                        style = type.body,
                        color = colors.textPrimary,
                        onOpenLink = onOpenLink,
                    )
                }
                PostReactionsBar(
                    post = post,
                    onReact = onReactToPost,
                )
            }
        }
        if (post.room != null && post.commentsEnabled) {
            HorizontalDivider(color = colors.separator)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = ClaritySpace.s12.dp, vertical = 4.dp),
            ) {
                val count = post.room!!.messageCount
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onOpenComments),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceSelected)
                            .border(1.dp, colors.accent, CircleShape)
                            .padding(horizontal = 12.dp, vertical = 7.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.SpacesDiscussion, size = 14.dp, tint = colors.accentText)
                        Text(
                            text = if (count > 0u) "${ClarityStrings.spacesComments} ($count)" else ClarityStrings.spacesComments,
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accentText,
                        )
                    }
                }
            }
        }
    }
}
