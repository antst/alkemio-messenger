package io.alkem.messenger.ui.spaces

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.RustSpacesContractHelpers
import io.alkem.messenger.core.SpaceScope
import io.alkem.messenger.core.evaluatePoll
import io.alkem.messenger.core.formatPollChoiceHint
import io.alkem.messenger.core.formatPollVotesCount
import io.alkem.messenger.core.formatResponsesCount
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
import io.alkem.messenger.ui.timeline.openSafeBrowserUrl
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiDockedMemoLayoutMode
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollResultsVisibility
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceDocumentSummary
import uniffi.alkemio_ffi.FfiSpaceMemberItem
import uniffi.alkemio_ffi.FfiSpaceMembershipStatus
import uniffi.alkemio_ffi.FfiSpaceStage
import uniffi.alkemio_ffi.FfiTimelineItem

/**
 * Adaptive Space Lens Working List + Post Reader + Unified Review Mode + 4-Tier Docked Memo
 * + Single Outline Sheet (`docs/SPACES-UX-CONCEPT.md` §§2–3.5, `WP-M7-1e`).
 *
 * - **Phone**: Compact 64–72 dp 2-line working-list rows (>= 6 above fold), `All · Posts · Docs · Updates`,
 *   deduplicated `Needs you (n)` band above `This stage · <Stage> ⌄`, tapping a row opens the Reader.
 * - **Tablet Landscape**: `360 dp Working List + Reader` (no pinned Switcher!), sidebar-swap Review Mode
 *   (`Review · <callout> · 2 / 3 ×`), and Rust-driven 4-tier Docked Memo layout preserving Discussion.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpaceLensWorkspace(
    uiState: AlkemioUiState,
    isCompact: Boolean,
    windowWidthDp: Int = if (isCompact) 393 else 1280,
    sidebarSwitcherContent: (@Composable (Modifier) -> Unit)? = null,
    onClearLens: () -> Unit,
    onSelectSpaceLens: (String) -> Unit,
    onTogglePinSpace: (String) -> Unit,
    onSelectScope: (SpaceScope) -> Unit,
    onSelectStage: (String?) -> Unit,
    onExpandNeedsYou: (Boolean) -> Unit = {},
    onOpenOutline: (Boolean) -> Unit,
    onDismissWelcome: () -> Unit,
    onJoinSpace: () -> Unit,
    onOpenPost: (FfiPostItem, Boolean) -> Unit,
    onClosePost: () -> Unit,
    onSetReviewMode: (Boolean) -> Unit,
    onSelectReviewResponse: (Int) -> Unit,
    onToggleReviewParentExpanded: (String) -> Unit = {},
    onTogglePollOption: (String, String) -> Unit,
    onSubmitPollVote: (String) -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary, String?, String?, String?) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)? = null,
    dockedMemoContent: (@Composable (modifier: Modifier, isOverlayDiscussionOpen: Boolean, onToggleOverlayDiscussion: (() -> Unit)?) -> Unit)? = null,
    onOpenLink: (String) -> Unit = {},
    onOpenComments: (FfiPostItem) -> Unit,
    onQuoteInDiscussion: (String, FfiPostItem) -> Unit,
    onCloseDiscussion: () -> Unit,
    onSetPhoneDiscussionSheetVisible: (Boolean) -> Unit,
    onDiscussionComposerChanged: (String) -> Unit,
    onClearDiscussionQuote: () -> Unit = {},
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val spaceSummary = uiState.activeSpaceSummary
    val detail = uiState.activeSpaceDetail
    val activePost = uiState.activeSpacePost
    val visibleStages = remember(detail) {
        detail?.stages?.filter { !it.isHidden }?.sortedBy { it.sortOrder }.orEmpty()
    }
    val isLandscapeTablet = !isCompact && windowWidthDp >= 900
    val dockedMemoLayout = remember(windowWidthDp) {
        RustSpacesContractHelpers.resolveDockedMemoLayout(windowWidthDp.coerceAtLeast(0).toUInt())
    }
    val hasDockedMemo = isLandscapeTablet && dockedMemoContent != null
    val usesOverlayDiscussionForMemo = hasDockedMemo &&
        dockedMemoLayout == FfiDockedMemoLayoutMode.REFERENCE_STRIP_OVERLAY_DRAWER
    val activeSideDiscussion = uiState.activeDiscussion?.takeIf {
        isLandscapeTablet && it.ownerTag != "updates" && it.ownerTag != "wopi" && it.ownerTag != "pdf"
    }
    val sheetDiscussion = uiState.activeDiscussion?.takeIf {
        (isCompact || !isLandscapeTablet) &&
            uiState.showPhoneDiscussionSheet &&
            it.ownerTag != "updates" &&
            it.ownerTag != "wopi" &&
            it.ownerTag != "pdf"
    }
    // Hoisted working-list scroll state keyed per Space: preserves scroll across Review/Switcher, starts at top on Space change (Opus #6, #10)
    val workingListState = key(uiState.activeSpaceLensId) { rememberLazyListState() }
    var referenceExpandedInMemo by remember(uiState.dockedSpaceMemoId) { mutableStateOf(false) }
    var overlayDiscussionVisibleInMemo by remember(uiState.dockedSpaceMemoId, usesOverlayDiscussionForMemo) {
        mutableStateOf(usesOverlayDiscussionForMemo && activeSideDiscussion != null)
    }
    LaunchedEffect(activeSideDiscussion?.roomId, usesOverlayDiscussionForMemo) {
        if (usesOverlayDiscussionForMemo && activeSideDiscussion != null) {
            overlayDiscussionVisibleInMemo = true
        }
    }
    var phoneDiscussionDetent by remember(sheetDiscussion?.roomId, uiState.phoneDiscussionDetentIndex) {
        mutableIntStateOf(uiState.phoneDiscussionDetentIndex.coerceIn(0, 2))
    }

    Box(modifier = modifier.fillMaxSize().background(colors.surfaceCanvas)) {
        if (isCompact || !isLandscapeTablet) {
            // ---- Phone & Portrait Tablet (`600–899 dp`) single-column flow ----
            Column(modifier = Modifier.fillMaxSize()) {
                if (!isCompact && uiState.showTabletSpacesSwitcher && sidebarSwitcherContent != null) {
                    // Portrait Tablet Switcher (B2)
                    sidebarSwitcherContent(Modifier.weight(1f).fillMaxWidth())
                } else if (activePost == null) {
                    SpaceLensCompactHeader(
                        spaceSummary = spaceSummary,
                        showBack = true,
                        onBack = onClearLens,
                        onOpenOutline = { onOpenOutline(true) },
                    )
                    HorizontalDivider(color = colors.separator)
                    SpaceWorkingListColumn(
                        uiState = uiState,
                        visibleStages = visibleStages,
                        isCompact = isCompact,
                        selectedPostId = null,
                        listState = workingListState,
                        onSelectScope = onSelectScope,
                        onSelectStage = onSelectStage,
                        onExpandNeedsYou = onExpandNeedsYou,
                        onOpenPost = { post -> onOpenPost(post, false) },
                        onOpenLink = onOpenLink,
                        onDiscussionComposerChanged = onDiscussionComposerChanged,
                        onClearDiscussionQuote = onClearDiscussionQuote,
                        onSendDiscussionMessage = onSendDiscussionMessage,
                        onToggleDiscussionReaction = onToggleDiscussionReaction,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                } else if (uiState.reviewModeActive) {
                    // Phone & Portrait Tablet Unified Response Reader (§3.1 #8, §3.3)
                    PortraitResponseReaderScreen(
                        calloutPost = activePost,
                        uiState = uiState,
                        onBack = { onSetReviewMode(false) },
                        onSelectResponse = onSelectReviewResponse,
                        onToggleParentExpanded = { onToggleReviewParentExpanded(activePost.id) },
                        onOpenDocument = { doc ->
                            onOpenDocument(doc, activePost.room?.id, activePost.title, activePost.url)
                        },
                        onDockMemo = null,
                        onOpenComments = {
                            val resp = uiState.reviewModeResponses.getOrNull(uiState.activeResponseIndex)
                            onOpenComments(resp ?: activePost)
                        },
                        onQuoteInDiscussion = { excerpt ->
                            val resp = uiState.reviewModeResponses.getOrNull(uiState.activeResponseIndex)
                            onQuoteInDiscussion(excerpt, resp ?: activePost)
                        },
                        onOpenLink = onOpenLink,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                } else {
                    // Phone & Portrait Tablet Post Reader (§3.1 #7)
                    ReturnStrip(
                        title = spaceSummary?.displayName ?: ClarityStrings.spacesTitle,
                        onClick = onClosePost,
                    )
                    PostReaderPane(
                        post = activePost,
                        uiState = uiState,
                        isCompact = isCompact,
                        onEnterReviewMode = { respIndex ->
                            onOpenPost(activePost, true)
                            if (respIndex > 0) onSelectReviewResponse(respIndex)
                        },
                        onTogglePollOption = onTogglePollOption,
                        onSubmitPollVote = onSubmitPollVote,
                        onOpenDocument = { doc ->
                            onOpenDocument(doc, activePost.room?.id, activePost.title, activePost.url)
                        },
                        onDockMemo = null,
                        onOpenComments = { onOpenComments(activePost) },
                        onQuoteInDiscussion = { excerpt -> onQuoteInDiscussion(excerpt, activePost) },
                        onSelectSpaceLens = onSelectSpaceLens,
                        onOpenLink = onOpenLink,
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    )
                }

                // In-layout unscrimmed Peek Comments bar (`72–96 dp`) so `‹ Previous · 1 / 2 · Next ›`
                // stays 100% visible above it with zero grey scrim (`ui-qa #1`, `#2`)!
                if (sheetDiscussion != null && phoneDiscussionDetent == 0) {
                    DiscussionPeekBar(
                        discussion = sheetDiscussion,
                        onExpand = { phoneDiscussionDetent = 1 },
                        onDismiss = { onSetPhoneDiscussionSheetVisible(false) },
                    )
                }
            }
        } else {
            // ---- Tablet Landscape: Rail (outside) + 360 dp Working List / Sidebar-Swap + Reader + Discussion ----
            val hideWorkingListForMemo = hasDockedMemo &&
                dockedMemoLayout != FfiDockedMemoLayoutMode.FULL_WORKBENCH &&
                !uiState.showTabletSpacesSwitcher
            val showFullReferenceBesideMemo = !hasDockedMemo ||
                dockedMemoLayout == FfiDockedMemoLayoutMode.FULL_WORKBENCH ||
                dockedMemoLayout == FfiDockedMemoLayoutMode.AUTO_HIDE_SIDEBAR
            val showReferenceStripAboveMemo = hasDockedMemo && !showFullReferenceBesideMemo
            val showSideBySideDiscussion = activeSideDiscussion != null && (
                !hasDockedMemo ||
                    dockedMemoLayout != FfiDockedMemoLayoutMode.REFERENCE_STRIP_OVERLAY_DRAWER
                )
            val displayPost = activePost ?: uiState.filteredSpacePosts.firstOrNull()
            val memoOwnerPost = uiState.dockedSpaceMemoOwnerId?.let { ownerId ->
                uiState.spacePosts.firstOrNull { it.id == ownerId }
                    ?: uiState.reviewModeResponses.firstOrNull { it.id == ownerId }
            } ?: displayPost

            Row(modifier = Modifier.fillMaxSize()) {
                // Column 2 (360 dp): Sidebar-only Switcher OR Review Queue (sidebar-swap) OR Working List
                if (!hideWorkingListForMemo) {
                    Column(
                        modifier = Modifier
                            .width(360.dp)
                            .fillMaxHeight()
                            .background(colors.surfaceSidebar),
                    ) {
                        when {
                            uiState.showTabletSpacesSwitcher && sidebarSwitcherContent != null -> {
                                sidebarSwitcherContent(Modifier.fillMaxSize())
                            }
                            uiState.reviewModeActive && activePost != null -> {
                                // Tablet Landscape sidebar-swap Review Queue (`Review · <callout> · 2 / 3 ×`, §3.2)
                                TabletReviewQueueSidebar(
                                    calloutPost = activePost,
                                    responses = uiState.reviewModeResponses,
                                    activeIndex = uiState.activeResponseIndex,
                                    isLoading = uiState.isLoadingResponses,
                                    onSelectResponse = onSelectReviewResponse,
                                    onExitReview = { onSetReviewMode(false) },
                                    modifier = Modifier.fillMaxSize(),
                                )
                            }
                            else -> {
                                SpaceLensCompactHeader(
                                    spaceSummary = spaceSummary,
                                    showBack = true,
                                    onBack = onClearLens,
                                    onOpenOutline = { onOpenOutline(true) },
                                )
                                HorizontalDivider(color = colors.separator)
                                SpaceWorkingListColumn(
                                    uiState = uiState,
                                    visibleStages = visibleStages,
                                    isCompact = false,
                                    selectedPostId = displayPost?.id,
                                    listState = workingListState,
                                    onSelectScope = onSelectScope,
                                    onSelectStage = onSelectStage,
                                    onExpandNeedsYou = onExpandNeedsYou,
                                    onOpenPost = { post -> onOpenPost(post, false) },
                                    onOpenLink = onOpenLink,
                                    onDiscussionComposerChanged = onDiscussionComposerChanged,
                                    onClearDiscussionQuote = onClearDiscussionQuote,
                                    onSendDiscussionMessage = onSendDiscussionMessage,
                                    onToggleDiscussionReaction = onToggleDiscussionReaction,
                                    modifier = Modifier.weight(1f).fillMaxWidth(),
                                )
                            }
                        }
                    }
                    VerticalDivider(color = colors.separator)
                }

                // Column 3: Active Canvas (Post Reader / Review Response Reader / Docked Memo + Reference Strip)
                if (showFullReferenceBesideMemo) {
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxHeight()
                            .background(colors.surfaceCanvas),
                    ) {
                        when {
                            uiState.activeSpaceScope == SpaceScope.UPDATES && !uiState.reviewModeActive -> {
                                val updatesDisc = uiState.activeDiscussion?.takeIf { it.ownerTag == "updates" }
                                if (updatesDisc != null) {
                                    DiscussionPanel(
                                        discussion = updatesDisc,
                                        mediaPathCache = uiState.mediaPathCache,
                                        showHeader = true,
                                        showCloseButton = false,
                                        onClose = {},
                                        onOpenLink = onOpenLink,
                                        onComposerTextChanged = onDiscussionComposerChanged,
                                        onClearQuote = onClearDiscussionQuote,
                                        onSend = onSendDiscussionMessage,
                                        onToggleReaction = onToggleDiscussionReaction,
                                        modifier = Modifier.fillMaxSize(),
                                    )
                                } else {
                                    Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize()) {
                                        Text(
                                            text = ClarityStrings.spacesUpdatesEmpty,
                                            style = type.secondary,
                                            color = colors.textSecondary,
                                        )
                                    }
                                }
                            }
                            uiState.reviewModeActive && activePost != null -> {
                                TabletResponseCanvas(
                                    calloutPost = activePost,
                                    uiState = uiState,
                                    onToggleParentExpanded = { onToggleReviewParentExpanded(activePost.id) },
                                    onOpenDocument = { doc ->
                                        onOpenDocument(doc, activePost.room?.id, activePost.title, activePost.url)
                                    },
                                    onDockMemo = onDockMemo,
                                    onOpenComments = {
                                        val resp = uiState.reviewModeResponses.getOrNull(uiState.activeResponseIndex)
                                        onOpenComments(resp ?: activePost)
                                    },
                                    onQuoteInDiscussion = { excerpt ->
                                        val resp = uiState.reviewModeResponses.getOrNull(uiState.activeResponseIndex)
                                        onQuoteInDiscussion(excerpt, resp ?: activePost)
                                    },
                                    onOpenLink = onOpenLink,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            }
                            displayPost != null -> {
                                PostReaderPane(
                                    post = displayPost,
                                    uiState = uiState,
                                    isCompact = false,
                                    onEnterReviewMode = { respIndex ->
                                        onOpenPost(displayPost, true)
                                        if (respIndex > 0) onSelectReviewResponse(respIndex)
                                    },
                                    onTogglePollOption = onTogglePollOption,
                                    onSubmitPollVote = onSubmitPollVote,
                                    onOpenDocument = { doc ->
                                        onOpenDocument(doc, displayPost.room?.id, displayPost.title, displayPost.url)
                                    },
                                    onDockMemo = onDockMemo,
                                    onOpenComments = { onOpenComments(displayPost) },
                                    onQuoteInDiscussion = { excerpt -> onQuoteInDiscussion(excerpt, displayPost) },
                                    onSelectSpaceLens = onSelectSpaceLens,
                                    onOpenLink = onOpenLink,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            }
                            else -> {
                                Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxSize()) {
                                    Text(
                                        text = ClarityStrings.spacesEmptyList,
                                        style = type.secondary,
                                        color = colors.textSecondary,
                                    )
                                }
                            }
                        }
                    }
                }

                // Docked Memo Pane (`§2` 4-tier responsive layout — NEVER closes Discussion!)
                if (hasDockedMemo) {
                    if (showFullReferenceBesideMemo) {
                        VerticalDivider(color = colors.separator)
                    }
                    Column(
                        modifier = Modifier
                            .weight(if (showFullReferenceBesideMemo) 1.15f else 1f)
                            .widthIn(min = 420.dp)
                            .fillMaxHeight(),
                    ) {
                        if (showReferenceStripAboveMemo) {
                            val refTitle = memoOwnerPost?.title
                                ?: spaceSummary?.displayName
                                ?: ClarityStrings.spacesTitle
                            DockedMemoReferenceStrip(
                                referenceTitle = refTitle,
                                referenceBody = memoOwnerPost?.description?.takeIf { it.isNotBlank() }
                                    ?: memoOwnerPost?.tagline,
                                expanded = referenceExpandedInMemo,
                                onToggleExpanded = { referenceExpandedInMemo = !referenceExpandedInMemo },
                            )
                        }
                        dockedMemoContent!!(
                            Modifier.weight(1f).fillMaxWidth(),
                            usesOverlayDiscussionForMemo && overlayDiscussionVisibleInMemo && activeSideDiscussion != null,
                            if (usesOverlayDiscussionForMemo) {
                                { overlayDiscussionVisibleInMemo = !overlayDiscussionVisibleInMemo }
                            } else {
                                null
                            },
                        )
                    }
                }

                // Attached Right-Hand Discussion Column (bound to object on its left; preserved across docking!)
                if (showSideBySideDiscussion) {
                    val sideDisc = activeSideDiscussion!!
                    VerticalDivider(color = colors.separator)
                    DiscussionPanel(
                        discussion = sideDisc,
                        mediaPathCache = uiState.mediaPathCache,
                        showHeader = true,
                        showCloseButton = true,
                        onClose = onCloseDiscussion,
                        onOpenLink = onOpenLink,
                        onComposerTextChanged = onDiscussionComposerChanged,
                        onClearQuote = onClearDiscussionQuote,
                        onSend = onSendDiscussionMessage,
                        onToggleReaction = onToggleDiscussionReaction,
                        modifier = Modifier
                            .width(340.dp)
                            .fillMaxHeight(),
                    )
                }
            }

            // `< 1000` docked Memo layout tier: attached Discussion overlay drawer (§2); closing releases RoomInterest (Opus #5)
            if (hasDockedMemo &&
                dockedMemoLayout == FfiDockedMemoLayoutMode.REFERENCE_STRIP_OVERLAY_DRAWER &&
                activeSideDiscussion != null &&
                overlayDiscussionVisibleInMemo
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.25f))
                        .clickable {
                            overlayDiscussionVisibleInMemo = false
                            onCloseDiscussion()
                        },
                ) {
                    DiscussionPanel(
                        discussion = activeSideDiscussion,
                        mediaPathCache = uiState.mediaPathCache,
                        showHeader = true,
                        showCloseButton = true,
                        onClose = {
                            overlayDiscussionVisibleInMemo = false
                            onCloseDiscussion()
                        },
                        onOpenLink = onOpenLink,
                        onComposerTextChanged = onDiscussionComposerChanged,
                        onClearQuote = onClearDiscussionQuote,
                        onSend = onSendDiscussionMessage,
                        onToggleReaction = onToggleDiscussionReaction,
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .width(360.dp)
                            .fillMaxHeight()
                            .clickable(enabled = false, onClick = {}),
                    )
                }
            }
        }

        // Tablet side-sheet Outline / Phone bottom-sheet Outline
        if (uiState.showSpaceOutlineSheet && detail != null) {
            if (isCompact) {
                ModalBottomSheet(
                    onDismissRequest = { onOpenOutline(false) },
                    sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                    containerColor = colors.surfaceOverlay,
                ) {
                    SpaceOutlineContent(
                        detail = detail,
                        members = uiState.activeSpaceMembers,
                        isJoining = uiState.isJoiningSpace,
                        onClose = { onOpenOutline(false) },
                        onSelectSubspace = { id ->
                            onOpenOutline(false)
                            onSelectSpaceLens(id)
                        },
                        onSelectStage = { stageId ->
                            onOpenOutline(false)
                            onSelectStage(stageId)
                        },
                        onTogglePin = { onTogglePinSpace(detail.summary.id) },
                        onJoinSpace = onJoinSpace,
                        onOpenVideoMeeting = { url -> openExternalVideoMeeting(context, url) },
                        onOpenInBrowser = { url -> openSafeBrowserUrl(context, url) },
                        showCloseButton = false,
                    )
                }
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.38f))
                        .clickable { onOpenOutline(false) },
                ) {
                    SpaceOutlineContent(
                        detail = detail,
                        members = uiState.activeSpaceMembers,
                        isJoining = uiState.isJoiningSpace,
                        onClose = { onOpenOutline(false) },
                        onSelectSubspace = { id ->
                            onOpenOutline(false)
                            onSelectSpaceLens(id)
                        },
                        onSelectStage = { stageId ->
                            onOpenOutline(false)
                            onSelectStage(stageId)
                        },
                        onTogglePin = { onTogglePinSpace(detail.summary.id) },
                        onJoinSpace = onJoinSpace,
                        onOpenVideoMeeting = { url -> openExternalVideoMeeting(context, url) },
                        onOpenInBrowser = { url -> openSafeBrowserUrl(context, url) },
                        showCloseButton = true,
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .width(380.dp)
                            .fillMaxHeight()
                            .background(colors.surfaceOverlay)
                            .clickable(enabled = false, onClick = {}),
                    )
                }
            }
        }

        // One-time Welcome modal sheet when `welcomedAtMs == null`
        if (uiState.showSpaceWelcomeSheet && detail != null) {
            ModalBottomSheet(
                onDismissRequest = onDismissWelcome,
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = colors.surfaceOverlay,
            ) {
                SpaceWelcomeSheetContent(
                    detail = detail,
                    onContinue = onDismissWelcome,
                )
            }
        }

        // Phone & Portrait Tablet Half / Full Comments ModalBottomSheet (Peek renders in-layout above without scrim!)
        if (sheetDiscussion != null && phoneDiscussionDetent > 0) {
            PhoneDiscussionBottomSheet(
                discussion = sheetDiscussion,
                mediaPathCache = uiState.mediaPathCache,
                initialDetentIndex = uiState.phoneDiscussionDetentIndex,
                detentIndexOverride = phoneDiscussionDetent,
                onDetentIndexChanged = { phoneDiscussionDetent = it },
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
private fun SpaceLensCompactHeader(
    spaceSummary: uniffi.alkemio_ffi.FfiSpaceSummary?,
    showBack: Boolean,
    onBack: () -> Unit,
    onOpenOutline: () -> Unit,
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
        if (showBack) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onBack)
                    .semantics { contentDescription = ClarityStrings.spacesTitle },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronLeft,
                    size = 20.dp,
                    tint = colors.accentText,
                )
            }
        }
        // Space title opens the single Outline sheet (§3.1 #5, §3.2)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .weight(1f)
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onOpenOutline)
                .padding(horizontal = 6.dp),
        ) {
            if (spaceSummary != null) {
                ClarityAvatar(
                    monogram = spaceSummary.avatarMonogram,
                    colorIndex = spaceSummary.avatarColorIndex,
                    size = 28.dp,
                    presenceBorderColor = colors.surfaceCanvas,
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = spaceSummary?.displayName ?: ClarityStrings.spacesTitle,
                    style = type.rowTitle.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            ClarityIconView(
                icon = ClarityIcon.ActionChevronDown,
                size = 14.dp,
                tint = colors.textSecondary,
            )
        }
    }
}

/**
 * Shared compact Space Working List (`docs/SPACES-UX-CONCEPT.md` §§3, 3.1 #4, 3.3):
 * - Scope chips: `All · Posts · Docs · Updates` (no `Needs you` chip!).
 * - Deduplicated `Needs you (n)` band (up to 3 rows + `+N more`, omitted when 0).
 * - `This stage · <Stage> ⌄` header always visible (never clipped to `"All…"`), authored order.
 * - Compact 64–72 dp, 2-line rows (>= 6 above fold on Phone). Zero inline polls or action buttons!
 */
@Composable
private fun SpaceWorkingListColumn(
    uiState: AlkemioUiState,
    visibleStages: List<FfiSpaceStage>,
    isCompact: Boolean,
    selectedPostId: String?,
    listState: LazyListState,
    onSelectScope: (SpaceScope) -> Unit,
    onSelectStage: (String?) -> Unit,
    onExpandNeedsYou: (Boolean) -> Unit,
    onOpenPost: (FfiPostItem) -> Unit,
    onOpenLink: (String) -> Unit,
    onDiscussionComposerChanged: (String) -> Unit,
    onClearDiscussionQuote: () -> Unit,
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val effectiveScope = if (uiState.activeSpaceScope == SpaceScope.NEEDS_YOU) SpaceScope.ALL else uiState.activeSpaceScope

    Column(modifier = modifier) {
        // Scope chips: `All · Posts · Docs · Updates` (§3)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = ClaritySpace.s12.dp, vertical = 2.dp),
        ) {
            listOf(
                SpaceScope.ALL to ClarityStrings.spacesScopeAll,
                SpaceScope.POSTS to ClarityStrings.spacesScopePosts,
                SpaceScope.DOCS to ClarityStrings.spacesScopeDocs,
                SpaceScope.UPDATES to ClarityStrings.spacesScopeUpdates,
            ).forEach { (scope, label) ->
                val selected = effectiveScope == scope
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable { onSelectScope(scope) },
                ) {
                    Text(
                        text = label,
                        style = type.caption.copy(
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        ),
                        color = if (selected) colors.textOnAccent else colors.textPrimary,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (selected) colors.accent else colors.surfaceRaised)
                            .border(
                                1.dp,
                                if (selected) colors.accent else colors.separator,
                                CircleShape,
                            )
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        when {
            effectiveScope == SpaceScope.UPDATES && isCompact -> {
                val updatesDiscussion = uiState.activeDiscussion?.takeIf { it.ownerTag == "updates" }
                if (updatesDiscussion != null) {
                    DiscussionPanel(
                        discussion = updatesDiscussion,
                        mediaPathCache = uiState.mediaPathCache,
                        showHeader = false,
                        showCloseButton = false,
                        onClose = {},
                        onOpenLink = onOpenLink,
                        onComposerTextChanged = onDiscussionComposerChanged,
                        onClearQuote = onClearDiscussionQuote,
                        onSend = onSendDiscussionMessage,
                        onToggleReaction = onToggleDiscussionReaction,
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp),
                    ) {
                        Text(
                            text = ClarityStrings.spacesUpdatesEmpty,
                            style = type.secondary,
                            color = colors.textSecondary,
                        )
                    }
                }
            }
            uiState.isLoadingSpaceLens && uiState.spacePosts.isEmpty() -> {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(24.dp),
                        strokeWidth = 2.dp,
                        color = colors.accent,
                    )
                }
            }
            else -> {
                val allScopedPosts = uiState.filteredSpacePosts
                val needsYouPosts = remember(allScopedPosts) {
                    allScopedPosts.filter { postNeedsUserAttention(it) }
                }
                val needsYouIds = remember(needsYouPosts) { needsYouPosts.map { it.id }.toSet() }
                val remainingPosts = remember(allScopedPosts, needsYouIds) {
                    allScopedPosts.filterNot { it.id in needsYouIds }
                }
                val showingAllStages = uiState.activeSpaceStageId == null
                val stageOrderById = remember(visibleStages) {
                    visibleStages.withIndex().associate { (idx, st) -> st.id to idx }
                }
                val activeStageName = visibleStages.firstOrNull { it.id == uiState.activeSpaceStageId }?.name
                    ?: ClarityStrings.spacesAllStages

                if (allScopedPosts.isEmpty()) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp),
                    ) {
                        Text(
                            text = ClarityStrings.spacesEmptyList,
                            style = type.secondary,
                            color = colors.textSecondary,
                        )
                    }
                } else {
                    LazyColumn(
                        state = listState,
                        contentPadding = PaddingValues(vertical = 4.dp),
                        modifier = Modifier.weight(1f).fillMaxWidth(),
                    ) {
                        // Deduplicated `Needs you (n)` band (up to 3 rows + `+N more`, omitted when 0)
                        if (needsYouPosts.isNotEmpty()) {
                            item(key = "band-needs-you-header") {
                                Text(
                                    text = ClarityStrings.spacesNeedsYouBand
                                        .replace("{count}", needsYouPosts.size.toString())
                                        .uppercase(),
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.accentText,
                                    modifier = Modifier.padding(horizontal = ClaritySpace.s16.dp, vertical = 6.dp),
                                )
                            }
                            val visibleNeedsYou = if (uiState.spacesNeedsYouExpanded) {
                                needsYouPosts
                            } else {
                                needsYouPosts.take(3)
                            }
                            items(items = visibleNeedsYou, key = { "ny-${it.id}" }) { post ->
                                SpaceWorkingListRow(
                                    post = post,
                                    isSelected = !isCompact && selectedPostId == post.id,
                                    needsAttention = true,
                                    onClick = { onOpenPost(post) },
                                )
                                HorizontalDivider(
                                    color = colors.separator,
                                    modifier = Modifier.padding(start = 52.dp),
                                )
                            }
                            if (!uiState.spacesNeedsYouExpanded && needsYouPosts.size > 3) {
                                item(key = "band-needs-you-more") {
                                    TextButton(
                                        onClick = { onExpandNeedsYou(true) },
                                        modifier = Modifier.padding(horizontal = ClaritySpace.s12.dp),
                                    ) {
                                        Text(
                                            text = ClarityStrings.spacesNeedsYouMore
                                                .replace("{count}", (needsYouPosts.size - 3).toString()),
                                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                            color = colors.accentText,
                                        )
                                    }
                                }
                            }
                        }

                        // `This stage · <Stage> ⌄` header (always visible, never clipped to "All…")
                        item(key = "header-this-stage") {
                            StageSelectorSectionHeader(
                                activeStageName = activeStageName,
                                visibleStages = visibleStages,
                                onSelectStage = onSelectStage,
                            )
                        }

                        if (showingAllStages && visibleStages.isNotEmpty()) {
                            // Group under each stage name in authored stage order (§3)
                            val groupedByStage = remainingPosts.groupBy { it.stageId }
                            val orderedStageKeys = groupedByStage.keys.sortedBy { stageId ->
                                stageOrderById[stageId] ?: Int.MAX_VALUE
                            }
                            orderedStageKeys.forEach { stageId ->
                                val stagePosts = groupedByStage[stageId].orEmpty()
                                val stageTitle = visibleStages.firstOrNull { it.id == stageId }?.name
                                    ?: stagePosts.firstOrNull()?.stageName
                                if (!stageTitle.isNullOrBlank()) {
                                    item(key = "stage-group-$stageId") {
                                        Text(
                                            text = stageTitle,
                                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                            color = colors.textSecondary,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.padding(
                                                start = ClaritySpace.s16.dp,
                                                end = ClaritySpace.s16.dp,
                                                top = 8.dp,
                                                bottom = 2.dp,
                                            ),
                                        )
                                    }
                                }
                                items(items = stagePosts, key = { "st-${it.id}" }) { post ->
                                    SpaceWorkingListRow(
                                        post = post,
                                        isSelected = !isCompact && selectedPostId == post.id,
                                        needsAttention = false,
                                        onClick = { onOpenPost(post) },
                                    )
                                    HorizontalDivider(
                                        color = colors.separator,
                                        modifier = Modifier.padding(start = 52.dp),
                                    )
                                }
                            }
                        } else {
                            // Specific stage selected: preserve authored order, omit stage label on rows
                            items(items = remainingPosts, key = { "row-${it.id}" }) { post ->
                                SpaceWorkingListRow(
                                    post = post,
                                    isSelected = !isCompact && selectedPostId == post.id,
                                    needsAttention = false,
                                    onClick = { onOpenPost(post) },
                                )
                                HorizontalDivider(
                                    color = colors.separator,
                                    modifier = Modifier.padding(start = 52.dp),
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
private fun StageSelectorSectionHeader(
    activeStageName: String,
    visibleStages: List<FfiSpaceStage>,
    onSelectStage: (String?) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var stageMenuExpanded by remember { mutableStateOf(false) }

    Box(modifier = Modifier.fillMaxWidth()) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 44.dp)
                .clickable(enabled = visibleStages.isNotEmpty()) { stageMenuExpanded = true }
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 6.dp),
        ) {
            Text(
                text = "${ClarityStrings.spacesThisStage.uppercase()} · $activeStageName",
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (visibleStages.isNotEmpty()) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronDown,
                    size = 13.dp,
                    tint = colors.textSecondary,
                )
            }
        }
        DropdownMenu(
            expanded = stageMenuExpanded,
            onDismissRequest = { stageMenuExpanded = false },
            containerColor = colors.surfaceOverlay,
        ) {
            DropdownMenuItem(
                text = {
                    Text(
                        text = ClarityStrings.spacesAllStages,
                        style = type.bodySmall,
                        color = colors.textPrimary,
                    )
                },
                onClick = {
                    stageMenuExpanded = false
                    onSelectStage(null)
                },
            )
            visibleStages.forEach { stage ->
                DropdownMenuItem(
                    text = {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                text = stage.name,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                            if (stage.isCurrent) {
                                Text(
                                    text = ClarityStrings.spacesCurrentStage,
                                    style = type.badge,
                                    color = colors.accentText,
                                )
                            }
                        }
                    },
                    onClick = {
                        stageMenuExpanded = false
                        onSelectStage(stage.id)
                    },
                )
            }
        }
    }
}

/**
 * Compact 64–72 dp, 2-line Space Working List row (`docs/SPACES-UX-CONCEPT.md` §3.1 #4):
 * - 24 dp type icon
 * - Line 1: 16 sp semibold title (1 line)
 * - Line 2: 14 sp single line of type-specific detail
 * - Trailing: unread/attention dot + subtle action hint (ZERO buttons, ZERO inline polls!)
 */
@Composable
private fun SpaceWorkingListRow(
    post: FfiPostItem,
    isSelected: Boolean,
    needsAttention: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val rowIcon = spacePostTypeIcon(post)
    val detailLine = formatSpacePostRowDetail(post)
    val actionHint = spacePostActionHint(post, needsAttention)
    val bg = if (isSelected) colors.surfaceSelected else Color.Transparent

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 64.dp, max = 72.dp)
            .background(bg)
            .clickable(onClick = onClick)
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp),
    ) {
        ClarityIconView(
            icon = rowIcon,
            size = 24.dp,
            tint = if (needsAttention || isSelected) colors.accentText else colors.textSecondary,
        )
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            Text(
                text = post.title,
                style = type.rowTitle.copy(
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.SemiBold,
                ),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = detailLine,
                style = type.secondary.copy(
                    fontSize = 14.sp,
                    lineHeight = 18.sp,
                ),
                color = if (isSelected) colors.textPrimary else colors.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (needsAttention || actionHint != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (actionHint != null) {
                    Text(
                        text = actionHint,
                        style = type.badge.copy(fontWeight = FontWeight.Normal),
                        color = colors.textSecondary,
                        maxLines = 1,
                    )
                }
                if (needsAttention) {
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(colors.accent),
                    )
                }
            }
        }
    }
}

internal fun postNeedsUserAttention(post: FfiPostItem): Boolean {
    val openUnvotedPoll = post.poll?.let { it.status == FfiPollStatus.OPEN && it.myVotes.isEmpty() } == true
    val openCalloutWithResponses = post.contentKind == FfiPostContentKind.CTA && post.responseCount > 0u
    return openUnvotedPoll || openCalloutWithResponses
}

private fun spacePostTypeIcon(post: FfiPostItem): ClarityIcon = when {
    post.poll != null -> ClarityIcon.SpacesPoll
    post.document?.docType == DocumentKind.MEMO -> ClarityIcon.DocMemo
    post.document?.docType == DocumentKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
    post.document?.docType == DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
    post.document?.docType == DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
    post.document?.docType == DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
    post.document?.docType == DocumentKind.OFFICE_TEXT -> ClarityIcon.DocOfficeText
    post.document?.docType == DocumentKind.PDF -> ClarityIcon.ComposerFile
    post.event != null -> ClarityIcon.NavCalendar
    post.contentKind == FfiPostContentKind.CTA -> ClarityIcon.SpacesOutline
    post.link != null -> ClarityIcon.MessageExternalLink
    else -> ClarityIcon.SpacesDiscussion
}

internal fun formatSpacePostRowDetail(post: FfiPostItem): String {
    post.poll?.let { poll ->
        val hasVoted = poll.myVotes.isNotEmpty()
        val showTotal = RustSpacesContractHelpers.shouldShowPollTotal(
            hasVoted = hasVoted,
            resultsVisibility = poll.resultsVisibility ?: FfiPollResultsVisibility.VISIBLE,
            hasTotal = poll.totalVotes != null,
        )
        return buildList {
            if (showTotal && poll.totalVotes != null) {
                add(formatPollVotesCount(poll.totalVotes!!))
            } else if (!hasVoted) {
                add(ClarityStrings.spacesPollResultsHidden)
            }
            if (poll.status == FfiPollStatus.CLOSED) {
                add(ClarityStrings.spacesPollClosed)
            } else {
                add(formatDatePill(post.updatedAtMs))
            }
        }.joinToString(" · ")
    }
    post.document?.let { doc ->
        val kindLabel = when (doc.docType) {
            DocumentKind.MEMO -> ClarityStrings.feedKindMemo
            DocumentKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
            DocumentKind.OFFICE_TEXT -> ClarityStrings.officeTypeText
            DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
            DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
            DocumentKind.OFFICE_DRAWING -> ClarityStrings.officeTypeDrawing
            DocumentKind.PDF -> ClarityStrings.pdfKindLabel
            DocumentKind.OTHER -> ClarityStrings.officeTypeText
        }
        return buildList {
            add(kindLabel)
            if (!doc.canEdit) add(ClarityStrings.officeViewOnly)
            post.room?.messageCount?.takeIf { it > 0u }?.let { add("${ClarityStrings.spacesComments} ($it)") }
        }.joinToString(" · ")
    }
    if (post.responseCount > 0u) {
        return buildList {
            add(formatResponsesCount(post.responseCount))
            post.room?.messageCount?.takeIf { it > 0u }?.let { add("${ClarityStrings.spacesComments} ($it)") }
        }.joinToString(" · ")
    }
    post.event?.let { ev ->
        return listOfNotNull(
            ev.startsAt?.takeIf { it.isNotBlank() } ?: ev.startsOn?.takeIf { it.isNotBlank() },
            ev.location?.takeIf { it.isNotBlank() },
        ).joinToString(" · ").ifEmpty { formatDatePill(post.updatedAtMs) }
    }
    return post.tagline?.takeIf { it.isNotBlank() }
        ?: post.author?.displayName?.let { "$it · ${formatDatePill(post.updatedAtMs)}" }
        ?: formatDatePill(post.updatedAtMs)
}

private fun spacePostActionHint(post: FfiPostItem, needsAttention: Boolean): String? = when {
    post.poll?.let { it.status == FfiPollStatus.OPEN && it.myVotes.isEmpty() } == true -> "Vote"
    needsAttention && post.responseCount > 0u -> "Review"
    else -> null
}

@Composable
fun ReturnStrip(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .fillMaxWidth()
            .background(colors.surfaceSidebar)
            .clickable(onClick = onClick)
            .padding(horizontal = ClaritySpace.s12.dp, vertical = 7.dp),
    ) {
        ClarityIconView(
            icon = ClarityIcon.ActionChevronLeft,
            size = 14.dp,
            tint = colors.accentText,
        )
        Text(
            text = ClarityStrings.spacesReturnTo.replace("{title}", title),
            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
            color = colors.accentText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    HorizontalDivider(color = colors.separator)
}

@Composable
private fun DockedMemoReferenceStrip(
    referenceTitle: String,
    referenceBody: String?,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceSidebar),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 44.dp)
                .clickable(onClick = onToggleExpanded)
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
        ) {
            ClarityIconView(
                icon = ClarityIcon.SpacesOutline,
                size = 14.dp,
                tint = colors.accentText,
            )
            Text(
                text = ClarityStrings.spacesMemoFromReference.replace("{title}", referenceTitle),
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = ClarityStrings.spacesMemoDockedBadge,
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.accentText,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.surfaceSelected)
                    .padding(horizontal = 8.dp, vertical = 2.dp),
            )
            ClarityIconView(
                icon = if (expanded) ClarityIcon.ActionChevronUp else ClarityIcon.ActionChevronDown,
                size = 14.dp,
                tint = colors.textSecondary,
            )
        }
        if (expanded && !referenceBody.isNullOrBlank()) {
            Text(
                text = referenceBody,
                style = type.secondary,
                color = colors.textSecondary,
                maxLines = 4,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(start = ClaritySpace.s16.dp, end = ClaritySpace.s16.dp, bottom = 10.dp),
            )
        }
        HorizontalDivider(color = colors.separator)
    }
}

/**
 * Poll Card Module enforcing Rust `shouldShowPollResults` & `shouldShowPollTotal`
 * (`results_visibility`: `visible` / `total-only` / `hidden`, never fabricating omitted counts, §3.5).
 */
@Composable
fun PollCardModule(
    poll: FfiPollContentView,
    draftSelection: Set<String>?,
    isSubmitting: Boolean,
    canVote: Boolean,
    compact: Boolean = false,
    onToggleOption: (String) -> Unit,
    onSubmit: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val activeSelection = draftSelection ?: poll.myVotes.toSet()
    val hasVoted = poll.myVotes.isNotEmpty()
    val isClosed = poll.status == FfiPollStatus.CLOSED
    val hasOptionCounts = poll.options.any { it.votes != null || it.percentage != null }
    val showOptionResults = RustSpacesContractHelpers.shouldShowPollResults(
        hasVoted = hasVoted,
        resultsVisibility = poll.resultsVisibility ?: FfiPollResultsVisibility.VISIBLE,
        hasOptionCounts = hasOptionCounts,
    )
    val showTotalVotes = RustSpacesContractHelpers.shouldShowPollTotal(
        hasVoted = hasVoted,
        resultsVisibility = poll.resultsVisibility ?: FfiPollResultsVisibility.VISIBLE,
        hasTotal = poll.totalVotes != null,
    )
    val pollEval = evaluatePoll(poll, activeSelection)
    val validToSubmit = !isClosed && canVote && !isSubmitting && pollEval.canSubmit
    val hasUnsavedDraft = draftSelection != null && draftSelection != poll.myVotes.toSet()

    Column(
        verticalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
            .padding(if (compact) 10.dp else ClaritySpace.s12.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityIconView(icon = ClarityIcon.SpacesPoll, size = 15.dp, tint = colors.accentText)
            Text(
                text = poll.question,
                style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = if (compact) 2 else 4,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (isClosed) {
                Text(
                    text = ClarityStrings.spacesPollClosed,
                    style = type.badge,
                    color = colors.textSecondary,
                )
            }
        }

        poll.options.sortedBy { it.sortOrder }.forEach { option ->
            val selected = option.id in activeSelection
            val shape = RoundedCornerShape(ClarityRadius.r6.dp)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .clip(shape)
                    .background(if (selected) colors.surfaceSelected else colors.surfaceRaised)
                    .border(
                        width = 1.dp,
                        color = if (selected) colors.accent else colors.separator,
                        shape = shape,
                    )
                    .clickable(enabled = !isClosed && canVote) { onToggleOption(option.id) }
                    .padding(horizontal = 12.dp, vertical = if (compact) 6.dp else 10.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(18.dp)
                        .clip(if (poll.allowsMultiple) RoundedCornerShape(4.dp) else CircleShape)
                        .background(if (selected) colors.accent else Color.Transparent)
                        .border(
                            width = 1.5.dp,
                            color = if (selected) colors.accent else colors.textSecondary,
                            shape = if (poll.allowsMultiple) RoundedCornerShape(4.dp) else CircleShape,
                        ),
                ) {
                    if (selected) {
                        ClarityIconView(
                            icon = ClarityIcon.ActionCheck,
                            size = 11.dp,
                            tint = colors.textOnAccent,
                        )
                    }
                }
                Text(
                    text = option.value,
                    style = type.bodySmall,
                    color = colors.textPrimary,
                    maxLines = if (compact) 2 else 3,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (showOptionResults) {
                    val resultText = when {
                        option.percentage != null -> "${option.percentage}%"
                        option.votes != null -> option.votes.toString()
                        else -> null
                    }
                    if (resultText != null) {
                        Text(
                            text = resultText,
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = if (selected) colors.accentText else colors.textSecondary,
                        )
                    }
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            val votesText = if (showTotalVotes) poll.totalVotes?.let { formatPollVotesCount(it) } else null
            val choiceHint = if (!isClosed) formatPollChoiceHint(pollEval) else null
            val metaText = buildList {
                if (hasVoted && !hasUnsavedDraft) add(ClarityStrings.spacesPollVoted)
                if (votesText != null) {
                    add(votesText)
                } else if (!showOptionResults && !hasVoted && !isClosed) {
                    add(ClarityStrings.spacesPollResultsHidden)
                }
                if (choiceHint != null) add(choiceHint)
            }.joinToString(" · ")

            Text(
                text = metaText,
                style = type.badge,
                color = colors.textSecondary,
                modifier = Modifier.weight(1f),
            )

            if (!isClosed && canVote) {
                Button(
                    onClick = onSubmit,
                    enabled = validToSubmit && (hasUnsavedDraft || !hasVoted),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    if (isSubmitting) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(14.dp),
                            strokeWidth = 2.dp,
                            color = colors.textOnAccent,
                        )
                    } else {
                        Text(
                            text = ClarityStrings.spacesPollSubmit,
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun SpaceDocumentBanner(
    doc: FfiSpaceDocumentSummary,
    isDocked: Boolean = false,
    onOpen: () -> Unit,
    onDockMemo: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r6.dp)
    val icon = when (doc.docType) {
        DocumentKind.MEMO -> ClarityIcon.DocMemo
        DocumentKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
        DocumentKind.OFFICE_TEXT -> ClarityIcon.DocOfficeText
        DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
        DocumentKind.PDF,
        DocumentKind.OTHER,
        -> ClarityIcon.ComposerFile
    }
    val typeLabel = when (doc.docType) {
        DocumentKind.MEMO -> ClarityStrings.feedKindMemo
        DocumentKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
        DocumentKind.OFFICE_TEXT -> ClarityStrings.officeTypeText
        DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing.name
        DocumentKind.PDF -> ClarityStrings.pdfKindLabel
        DocumentKind.OTHER -> ClarityStrings.officeTypeText
    }.let {
        if (doc.docType == DocumentKind.OFFICE_DRAWING) ClarityStrings.officeTypeDrawing else it
    }
    val openLabel = when {
        doc.docType == DocumentKind.PDF -> ClarityStrings.pdfOpenDocument
        onDockMemo != null && doc.docType == DocumentKind.MEMO -> ClarityStrings.spacesMemoPopout
        else -> ClarityStrings.officeOpenDocument
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, shape)
            .clickable(onClick = if (onDockMemo != null && doc.docType == DocumentKind.MEMO) onDockMemo else onOpen)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(34.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .background(colors.surfaceSelected),
        ) {
            ClarityIconView(icon = icon, size = 18.dp, tint = colors.accentText)
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = doc.title,
                style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val meta = if (!doc.canEdit) "$typeLabel · ${ClarityStrings.officeViewOnly}" else typeLabel
            Text(
                text = meta,
                style = type.badge,
                color = colors.textSecondary,
            )
        }
        if (onDockMemo != null && doc.docType == DocumentKind.MEMO) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                    .clickable(onClick = onDockMemo),
            ) {
                Text(
                    text = if (isDocked) ClarityStrings.spacesMemoShowingBeside else ClarityStrings.spacesMemoOpenBeside,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = if (isDocked) colors.accentText else colors.textOnAccent,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(if (isDocked) colors.surfaceSelected else colors.accent)
                        .border(1.dp, colors.accent, CircleShape)
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                )
            }
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                .clickable(onClick = onOpen),
        ) {
            Text(
                text = openLabel,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.accentText,
            )
        }
    }
}

/**
 * Post Reader (`docs/SPACES-UX-CONCEPT.md` §3.1 #7): full body, supporting docs/polls/events/links,
 * vertical Responses list (tapping any response enters unified Review Mode), and persistent bottom
 * Comments bar. Zero author chips and zero `Posts | Review Mode` tab toggle!
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PostReaderPane(
    post: FfiPostItem,
    uiState: AlkemioUiState,
    isCompact: Boolean,
    onEnterReviewMode: (Int) -> Unit,
    onTogglePollOption: (String, String) -> Unit,
    onSubmitPollVote: (String) -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)? = null,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onSelectSpaceLens: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val responses = if (uiState.activeSpacePost?.id == post.id) uiState.reviewModeResponses else emptyList()
    val fullBody = post.description?.takeIf { it.isNotBlank() } ?: post.tagline.orEmpty()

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
                verticalArrangement = Arrangement.spacedBy(14.dp),
                modifier = Modifier
                    .widthIn(max = ClarityLayout.textMeasure.dp)
                    .fillMaxWidth(),
            ) {
                Text(
                    text = post.title,
                    style = type.title,
                    color = colors.textPrimary,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    post.author?.let { author ->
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
                if (fullBody.isNotBlank()) {
                    LinkifiedText(
                        text = fullBody,
                        style = type.body,
                        color = colors.textPrimary,
                        onOpenLink = onOpenLink,
                    )
                }
                post.poll?.let { poll ->
                    PollCardModule(
                        poll = poll,
                        draftSelection = uiState.pollDraftSelections[post.id],
                        isSubmitting = post.id in uiState.submittingPollPostIds,
                        canVote = post.can.vote,
                        onToggleOption = { optionId -> onTogglePollOption(post.id, optionId) },
                        onSubmit = { onSubmitPollVote(post.id) },
                    )
                }
                post.document?.let { doc ->
                    SpaceDocumentBanner(
                        doc = doc,
                        isDocked = uiState.dockedSpaceMemoId == doc.id,
                        onOpen = { onOpenDocument(doc) },
                        onDockMemo = if (!isCompact && doc.docType == DocumentKind.MEMO && onDockMemo != null) {
                            { onDockMemo(doc) }
                        } else {
                            null
                        },
                    )
                }
                post.event?.let { ev ->
                    val whenLine = listOfNotNull(
                        ev.startsOn?.takeIf { it.isNotBlank() } ?: ev.startsAt?.takeIf { it.isNotBlank() },
                        ev.location?.takeIf { it.isNotBlank() },
                    ).joinToString(" · ")
                    if (whenLine.isNotEmpty()) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.NavCalendar, size = 16.dp, tint = colors.accentText)
                            Text(text = whenLine, style = type.bodySmall, color = colors.textPrimary)
                        }
                    }
                }
                post.link?.let { link ->
                    OutlinedButton(onClick = { onOpenLink(link.url) }) {
                        ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.accentText)
                        Spacer(Modifier.width(6.dp))
                        Text(text = link.title ?: link.url, color = colors.accentText)
                    }
                }
                if (post.curatedSpaces.isNotEmpty()) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        post.curatedSpaces.forEach { sp ->
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                modifier = Modifier
                                    .heightIn(min = 48.dp)
                                    .clip(CircleShape)
                                    .background(colors.surfaceSelected)
                                    .clickable { onSelectSpaceLens(sp.id) }
                                    .padding(horizontal = 12.dp, vertical = 8.dp),
                            ) {
                                ClarityIconView(icon = ClarityIcon.NavSpaces, size = 14.dp, tint = colors.accentText)
                                Text(
                                    text = sp.displayName,
                                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.accentText,
                                )
                            }
                        }
                    }
                }

                // Vertical Responses list (tapping any response opens Unified Review Mode!)
                if (post.responseCount > 0u || responses.isNotEmpty()) {
                    HorizontalDivider(color = colors.separator)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Text(
                            text = formatResponsesCount(
                                responses.size.coerceAtLeast(post.responseCount.toInt()).toUInt(),
                            ).uppercase(),
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textSecondary,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = { onEnterReviewMode(0) }) {
                            Text(
                                text = ClarityStrings.spacesReviewMode,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                            )
                        }
                    }
                    responses.forEachIndexed { idx, resp ->
                        val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
                        Column(
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(cardShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, cardShape)
                                .clickable { onEnterReviewMode(idx) }
                                .padding(ClaritySpace.s12.dp),
                        ) {
                            Text(
                                text = resp.title,
                                style = type.rowTitle,
                                color = colors.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = listOfNotNull(
                                    resp.author?.displayName,
                                    formatDatePill(resp.updatedAtMs),
                                ).joinToString(" · "),
                                style = type.caption,
                                color = colors.textSecondary,
                            )
                            val excerpt = resp.tagline?.takeIf { it.isNotBlank() } ?: resp.description
                            if (!excerpt.isNullOrBlank()) {
                                Text(
                                    text = excerpt,
                                    style = type.secondary,
                                    color = colors.textSecondary,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }
        }

        // Persistent bottom action bar for Post Reader (§3.1 #7)
        if (post.room != null && post.commentsEnabled) {
            HorizontalDivider(color = colors.separator)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = ClaritySpace.s12.dp, vertical = 4.dp),
            ) {
                val count = post.room!!.messageCount
                ActionPill(
                    icon = ClarityIcon.SpacesDiscussion,
                    label = if (count > 0u) "${ClarityStrings.spacesComments} ($count)" else ClarityStrings.spacesComments,
                    accent = true,
                    onClick = onOpenComments,
                )
                ActionPill(
                    icon = ClarityIcon.SpacesQuote,
                    label = ClarityStrings.spacesQuoteInDiscussion,
                    accent = false,
                    onClick = { onQuoteInDiscussion(fullBody.ifBlank { post.title }) },
                )
            }
        }
    }
}

/**
 * Tablet Landscape sidebar-swap Review Queue (`Review · <callout> · 2 / 3 ×`, §3.2).
 * Replaces the working list in column 2; Discussion follows each selected response.
 */
@Composable
private fun TabletReviewQueueSidebar(
    calloutPost: FfiPostItem,
    responses: List<FfiPostItem>,
    activeIndex: Int,
    isLoading: Boolean,
    onSelectResponse: (Int) -> Unit,
    onExitReview: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val total = responses.size.coerceAtLeast(calloutPost.responseCount.toInt())
    val current = if (total > 0) (activeIndex + 1).coerceIn(1, total) else 0
    val headerText = ClarityStrings.spacesReviewHeader
        .replace("{title}", calloutPost.title)
        .replace("{current}", current.toString())
        .replace("{total}", total.toString())

    Column(modifier = modifier.background(colors.surfaceSidebar)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 52.dp)
                .padding(start = ClaritySpace.s16.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
        ) {
            Text(
                text = headerText,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onExitReview)
                    .semantics { contentDescription = ClarityStrings.spacesCmdExitReview },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionClose,
                    size = 16.dp,
                    tint = colors.textSecondary,
                )
            }
        }
        HorizontalDivider(color = colors.separator)

        when {
            isLoading && responses.isEmpty() -> {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth()) {
                    CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp, color = colors.accent)
                }
            }
            responses.isEmpty() -> {
                Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp)) {
                    Text(text = ClarityStrings.spacesEmptyList, style = type.secondary, color = colors.textSecondary)
                }
            }
            else -> {
                LazyColumn(modifier = Modifier.weight(1f).fillMaxWidth()) {
                    itemsIndexed(items = responses, key = { _, r -> r.id }) { idx, resp ->
                        val selected = idx == activeIndex
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 64.dp)
                                .background(if (selected) colors.surfaceSelected else Color.Transparent)
                                .clickable { onSelectResponse(idx) }
                                .padding(horizontal = ClaritySpace.s16.dp, vertical = 10.dp),
                        ) {
                            resp.author?.let { author ->
                                ClarityAvatar(
                                    monogram = author.avatarMonogram,
                                    colorIndex = author.avatarColorIndex,
                                    size = 30.dp,
                                    presenceBorderColor = if (selected) colors.surfaceSelected else colors.surfaceSidebar,
                                )
                            }
                            Column(
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                modifier = Modifier.weight(1f),
                            ) {
                                Text(
                                    text = resp.title,
                                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = listOfNotNull(
                                        resp.author?.displayName,
                                        formatDatePill(resp.updatedAtMs),
                                    ).joinToString(" · "),
                                    style = type.caption,
                                    color = if (selected) colors.textPrimary else colors.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        HorizontalDivider(color = colors.separator)
                    }
                }
            }
        }
    }
}

/**
 * Collapsed 1-line parent reference strip (`Responding to: <title> ⌄`) expanding inline up to 40% height,
 * remembered per callout (`docs/SPACES-UX-CONCEPT.md` §§3.1 #8, 3.2).
 */
@Composable
private fun CollapsedParentReferenceStrip(
    calloutPost: FfiPostItem,
    expanded: Boolean,
    maxExpandedHeight: Dp = 200.dp,
    onToggleExpanded: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val parentBody = calloutPost.description?.takeIf { it.isNotBlank() } ?: calloutPost.tagline.orEmpty()

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceSidebar),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .clickable(onClick = onToggleExpanded)
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
        ) {
            Text(
                text = ClarityStrings.spacesRespondingTo.replace("{title}", calloutPost.title),
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            ClarityIconView(
                icon = if (expanded) ClarityIcon.ActionChevronUp else ClarityIcon.ActionChevronDown,
                size = 14.dp,
                tint = colors.textSecondary,
            )
        }
        if (expanded && parentBody.isNotBlank()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = maxExpandedHeight)
                    .verticalScroll(rememberScrollState())
                    .padding(start = ClaritySpace.s16.dp, end = ClaritySpace.s16.dp, bottom = 12.dp),
            ) {
                Text(
                    text = parentBody,
                    style = type.secondary,
                    color = colors.textSecondary,
                )
            }
        }
        HorizontalDivider(color = colors.separator)
    }
}

/**
 * Tablet Landscape Response Canvas (collapsed parent strip capped at 40% height + active response body).
 */
@Composable
private fun TabletResponseCanvas(
    calloutPost: FfiPostItem,
    uiState: AlkemioUiState,
    onToggleParentExpanded: () -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)?,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val activeResponse = uiState.reviewModeResponses.getOrNull(uiState.activeResponseIndex)
    val parentExpanded = calloutPost.id in uiState.expandedReviewParentPostIds

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val parentCap = (maxHeight * 0.4f).coerceAtLeast(120.dp)
        Column(modifier = Modifier.fillMaxSize()) {
            CollapsedParentReferenceStrip(
                calloutPost = calloutPost,
                expanded = parentExpanded,
                maxExpandedHeight = parentCap,
                onToggleExpanded = onToggleParentExpanded,
            )
            ResponseContentBody(
                response = activeResponse,
                uiState = uiState,
                isCompact = false,
                onOpenDocument = onOpenDocument,
                onDockMemo = onDockMemo,
                onOpenComments = onOpenComments,
                onQuoteInDiscussion = onQuoteInDiscussion,
                onOpenLink = onOpenLink,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        }
    }
}

/**
 * Phone & Portrait Tablet Response Reader (`§3.1 #8`, `§3.3`):
 * - Collapsed 1-line parent reference strip (`Responding to: … ⌄`, capped at 40% height)
 * - Full contribution body (ZERO author chips, ZERO mode toggle, ZERO horizontal swipe!)
 * - Bottom thumb bar: `‹ Previous · 1 / 2 · Next ›` + `Comments` trigger
 */
@Composable
private fun PortraitResponseReaderScreen(
    calloutPost: FfiPostItem,
    uiState: AlkemioUiState,
    onBack: () -> Unit,
    onSelectResponse: (Int) -> Unit,
    onToggleParentExpanded: () -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)?,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val responses = uiState.reviewModeResponses
    val activeResponse = responses.getOrNull(uiState.activeResponseIndex)
    val total = responses.size
    val current = if (total > 0) (uiState.activeResponseIndex + 1).coerceIn(1, total) else 0
    val hasPrev = total > 0 && uiState.activeResponseIndex > 0
    val hasNext = total > 0 && uiState.activeResponseIndex < responses.lastIndex
    val parentExpanded = calloutPost.id in uiState.expandedReviewParentPostIds

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val parentCap = (maxHeight * 0.4f).coerceAtLeast(120.dp)
        Column(modifier = Modifier.fillMaxSize()) {
            ReturnStrip(title = calloutPost.title, onClick = onBack)
            CollapsedParentReferenceStrip(
                calloutPost = calloutPost,
                expanded = parentExpanded,
                maxExpandedHeight = parentCap,
                onToggleExpanded = onToggleParentExpanded,
            )
            ResponseContentBody(
                response = activeResponse,
                uiState = uiState,
                isCompact = true,
                onOpenDocument = onOpenDocument,
                onDockMemo = onDockMemo,
                onOpenComments = onOpenComments,
                onQuoteInDiscussion = onQuoteInDiscussion,
                onOpenLink = onOpenLink,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
            HorizontalDivider(color = colors.separator)
            // Bottom thumb stepping bar: `‹ Previous · 1 / 2 · Next ›` + Comments trigger
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .clickable(enabled = hasPrev) { onSelectResponse(uiState.activeResponseIndex - 1) }
                        .padding(horizontal = 10.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronLeft,
                        size = 16.dp,
                        tint = if (hasPrev) colors.accentText else colors.textTertiary,
                    )
                    Text(
                        text = ClarityStrings.mediaPrevious,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (hasPrev) colors.accentText else colors.textTertiary,
                    )
                }
                Text(
                    text = if (total > 0) "$current / $total" else "—",
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textSecondary,
                    modifier = Modifier.padding(horizontal = 6.dp),
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .clickable(enabled = hasNext) { onSelectResponse(uiState.activeResponseIndex + 1) }
                        .padding(horizontal = 10.dp),
                ) {
                    Text(
                        text = ClarityStrings.activityQueueNext,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (hasNext) colors.accentText else colors.textTertiary,
                    )
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronRight,
                        size = 16.dp,
                        tint = if (hasNext) colors.accentText else colors.textTertiary,
                    )
                }
                Spacer(Modifier.weight(1f))
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onOpenComments)
                        .semantics { contentDescription = ClarityStrings.spacesComments },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.SpacesDiscussion,
                        size = 18.dp,
                        tint = colors.accentText,
                    )
                }
            }
        }
    }
}

@Composable
private fun ResponseContentBody(
    response: FfiPostItem?,
    uiState: AlkemioUiState,
    isCompact: Boolean,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)?,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    if (response == null) {
        Box(contentAlignment = Alignment.Center, modifier = modifier.padding(ClaritySpace.s24.dp)) {
            if (uiState.isLoadingResponses) {
                CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp, color = colors.accent)
            } else {
                Text(text = ClarityStrings.spacesEmptyList, style = type.secondary, color = colors.textSecondary)
            }
        }
        return
    }

    val body = response.description?.takeIf { it.isNotBlank() } ?: response.tagline.orEmpty()
    Box(
        contentAlignment = Alignment.TopCenter,
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(ClaritySpace.s16.dp),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .widthIn(max = ClarityLayout.textMeasure.dp)
                .fillMaxWidth(),
        ) {
            Text(
                text = response.title,
                style = type.title,
                color = colors.textPrimary,
            )
            response.author?.let { author ->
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
                        text = "${author.displayName} · ${formatDatePill(response.updatedAtMs)}",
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
            response.document?.let { doc ->
                SpaceDocumentBanner(
                    doc = doc,
                    isDocked = uiState.dockedSpaceMemoId == doc.id,
                    onOpen = { onOpenDocument(doc) },
                    onDockMemo = if (!isCompact && doc.docType == DocumentKind.MEMO && onDockMemo != null) {
                        { onDockMemo(doc) }
                    } else {
                        null
                    },
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ActionPill(
                    icon = ClarityIcon.SpacesQuote,
                    label = ClarityStrings.spacesQuoteInDiscussion,
                    accent = false,
                    onClick = { onQuoteInDiscussion(body.ifBlank { response.title }) },
                )
                ActionPill(
                    icon = ClarityIcon.SpacesDiscussion,
                    label = ClarityStrings.spacesComments,
                    accent = true,
                    onClick = onOpenComments,
                )
            }
        }
    }
}

/**
 * Single Space Outline Sheet (`docs/SPACES-UX-CONCEPT.md` §3.1 #5, §3.5):
 * Shows description, Subspaces, Stages, and Leads & Members BEFORE Space actions
 * (`Unpin`, `Join video meeting ↗`, `Open in browser ↗`).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SpaceOutlineContent(
    detail: FfiSpaceDetail,
    members: List<FfiSpaceMemberItem>,
    isJoining: Boolean,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onSelectSubspace: (String) -> Unit,
    onSelectStage: (String?) -> Unit,
    onTogglePin: () -> Unit,
    onJoinSpace: () -> Unit,
    onOpenVideoMeeting: (String) -> Unit,
    onOpenInBrowser: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val visibleStages = detail.stages.filter { !it.isHidden }.sortedBy { it.sortOrder }

    Column(
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = detail.summary.avatarMonogram,
                colorIndex = detail.summary.avatarColorIndex,
                size = 40.dp,
                presenceBorderColor = colors.surfaceOverlay,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = detail.summary.displayName,
                    style = type.title,
                    color = colors.textPrimary,
                )
                Text(
                    text = ClarityStrings.spacesOutline,
                    style = type.caption,
                    color = colors.textSecondary,
                )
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
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 16.dp, tint = colors.textSecondary)
                }
            }
        }

        // Description
        val desc = detail.description?.takeIf { it.isNotBlank() } ?: detail.summary.tagline
        if (!desc.isNullOrBlank()) {
            Text(text = desc, style = type.bodySmall, color = colors.textPrimary)
        }

        // Non-member Join action + `wouldJoin` preview notice
        val isMember = detail.membership.status == FfiSpaceMembershipStatus.MEMBER
        if (!isMember && (detail.can.join || detail.can.apply)) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.accent.copy(alpha = 0.45f), RoundedCornerShape(ClarityRadius.r10.dp))
                    .padding(ClaritySpace.s12.dp),
            ) {
                if (detail.membership.wouldJoin.isNotEmpty()) {
                    val spacesList = detail.membership.wouldJoin.joinToString(", ") { it.displayName }
                    Text(
                        text = ClarityStrings.spacesWouldJoinNotice.replace("{spaces}", spacesList),
                        style = type.caption,
                        color = colors.textSecondary,
                    )
                }
                Button(
                    onClick = onJoinSpace,
                    enabled = !isJoining,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = if (detail.can.join) ClarityStrings.spacesJoinSpace else ClarityStrings.spacesApplySpace,
                    )
                }
            }
        }

        // Subspaces
        if (detail.subspaces.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.spacesSubspaces.uppercase(),
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                detail.subspaces.forEach { sub ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .clickable { onSelectSubspace(sub.id) }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        ClarityAvatar(
                            monogram = sub.avatarMonogram,
                            colorIndex = sub.avatarColorIndex,
                            size = 28.dp,
                            presenceBorderColor = colors.surfaceRaised,
                        )
                        Text(
                            text = sub.displayName,
                            style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                            color = colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        ClarityIconView(icon = ClarityIcon.ActionChevronRight, size = 15.dp, tint = colors.textTertiary)
                    }
                }
            }
        }

        // Stages
        if (visibleStages.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.spacesStages.uppercase(),
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                visibleStages.forEach { stage ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .clickable { onSelectStage(stage.id) }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.SpacesStage, size = 14.dp, tint = colors.accentText)
                        Column(
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            modifier = Modifier.weight(1f),
                        ) {
                            Text(
                                text = stage.name,
                                style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                                color = colors.textPrimary,
                            )
                            stage.description?.takeIf { it.isNotBlank() }?.let { stageDesc ->
                                Text(
                                    text = stageDesc,
                                    style = type.caption,
                                    color = colors.textSecondary,
                                )
                            }
                        }
                        if (stage.isCurrent) {
                            Text(
                                text = ClarityStrings.spacesCurrentStage,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accentText,
                            )
                        }
                    }
                }
            }
        }

        // Leads & Members (compact FlowRow chips so Space Actions stay cleanly visible without clipping!)
        if (detail.leads.isNotEmpty() || members.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            if (detail.leads.isNotEmpty()) {
                Text(
                    text = ClarityStrings.spacesLeads.uppercase(),
                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textSecondary,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    detail.leads.forEach { lead ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(start = 4.dp, end = 10.dp, top = 3.dp, bottom = 3.dp),
                        ) {
                            ClarityAvatar(
                                monogram = lead.avatarMonogram,
                                colorIndex = lead.avatarColorIndex,
                                size = 22.dp,
                                presenceBorderColor = colors.surfaceRaised,
                            )
                            Text(text = lead.displayName, style = type.caption, color = colors.textPrimary)
                        }
                    }
                }
            }
            if (members.isNotEmpty()) {
                Text(
                    text = "${ClarityStrings.spacesMembers.uppercase()} (${members.size})",
                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textSecondary,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    members.take(12).forEach { member ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(start = 4.dp, end = 10.dp, top = 3.dp, bottom = 3.dp),
                        ) {
                            ClarityAvatar(
                                monogram = member.actor.avatarMonogram,
                                colorIndex = member.actor.avatarColorIndex,
                                size = 20.dp,
                                presenceBorderColor = colors.surfaceRaised,
                            )
                            Text(
                                text = member.actor.displayName,
                                style = type.caption,
                                color = colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }

        // Space Actions BELOW Space structure (`Unpin`, `Join video meeting ↗`, `Open in browser ↗`, §3.5)
        HorizontalDivider(color = colors.separator)
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            OutlinedButton(
                onClick = onTogglePin,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) {
                ClarityIconView(
                    icon = if (detail.summary.isPinnedLocal) ClarityIcon.ActionUnpin else ClarityIcon.ActionPin,
                    size = 15.dp,
                    tint = colors.textPrimary,
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (detail.summary.isPinnedLocal) ClarityStrings.spacesUnpin else ClarityStrings.spacesPin,
                    color = colors.textPrimary,
                )
            }

            detail.videoCallUrl?.trim()?.takeIf { it.isNotEmpty() }?.let { meetingUrl ->
                OutlinedButton(
                    onClick = { onOpenVideoMeeting(meetingUrl) },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.accentText)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "${ClarityStrings.spacesJoinVideoMeeting} ↗",
                        color = colors.accentText,
                    )
                }
            }

            detail.summary.url?.trim()?.takeIf { it.isNotEmpty() }?.let { browserUrl ->
                TextButton(
                    onClick = { onOpenInBrowser(browserUrl) },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 14.dp, tint = colors.textSecondary)
                    Spacer(Modifier.width(6.dp))
                    Text(text = "${ClarityStrings.spacesOpenInBrowser} ↗", color = colors.textSecondary)
                }
            }
        }

        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun SpaceWelcomeSheetContent(
    detail: FfiSpaceDetail,
    onContinue: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = ClaritySpace.s24.dp, vertical = ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ClarityAvatar(
                monogram = detail.summary.avatarMonogram,
                colorIndex = detail.summary.avatarColorIndex,
                size = 44.dp,
                presenceBorderColor = colors.surfaceOverlay,
            )
            Text(
                text = ClarityStrings.spacesWelcomeTitle.replace("{space}", detail.summary.displayName),
                style = type.title,
                color = colors.textPrimary,
            )
        }
        val intro = detail.description?.takeIf { it.isNotBlank() } ?: detail.summary.tagline
        if (!intro.isNullOrBlank()) {
            Text(text = intro, style = type.body, color = colors.textSecondary)
        }
        Button(
            onClick = onContinue,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.accent,
                contentColor = colors.textOnAccent,
            ),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(ClarityStrings.spacesWelcomeContinue)
        }
        Spacer(Modifier.height(12.dp))
    }
}

@Composable
private fun ActionPill(
    icon: ClarityIcon,
    label: String,
    accent: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(onClick = onClick),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .clip(CircleShape)
                .background(if (accent) colors.surfaceSelected else colors.surfaceCanvas)
                .border(
                    width = 1.dp,
                    color = if (accent) colors.accent else colors.separator,
                    shape = CircleShape,
                )
                .padding(horizontal = 10.dp, vertical = 7.dp),
        ) {
            ClarityIconView(
                icon = icon,
                size = 13.dp,
                tint = if (accent) colors.accentText else colors.textSecondary,
            )
            Text(
                text = label,
                style = type.caption.copy(fontWeight = FontWeight.Medium),
                color = if (accent) colors.accentText else colors.textPrimary,
            )
        }
    }
}

private fun openExternalVideoMeeting(context: android.content.Context, rawUrl: String) {
    val trimmed = rawUrl.trim()
    val parsed = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return
    val scheme = parsed.scheme?.lowercase()
    if (scheme != "https" && scheme != "http") return
    runCatching {
        val intent = Intent(Intent.ACTION_VIEW, parsed).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }
}
