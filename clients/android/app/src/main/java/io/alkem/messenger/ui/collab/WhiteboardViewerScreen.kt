package io.alkem.messenger.ui.collab

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import io.alkem.messenger.core.ActiveBoardState
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.ui.activity.isSafeHttpUrl
import io.alkem.messenger.ui.timeline.openSafeBrowserUrl
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.BoardCameraRequest
import uniffi.alkemio_ffi.BoardCursor
import uniffi.alkemio_ffi.BoardFrameInfo
import uniffi.alkemio_ffi.BoardRect
import uniffi.alkemio_ffi.CollabBanner
import uniffi.alkemio_ffi.CollabPhase
import java.io.File
import kotlin.math.roundToInt

/**
 * Native Android Read-Only Whiteboard Viewer (`WP-COLLAB-2b`):
 * - 56 dp Clarity header: Back / Title / `"View only"` pill / Countdown timer / Collaborators
 *   presence pill ("Follow {name}") / Frames jumper / `⋯` overflow menu.
 * - Compact phone (`!isTablet`): calm subtle banner (`board.view_only_phone`).
 * - Native `Canvas` AKDL v1/v2 viewport-culled renderer with local camera & clipped `BitmapShader`
 *   tiles, floating Zoom HUD (`-`, `100%`, `+`, `Zoom to Fit`, `Scroll back to content`), and
 *   tablet hardware keyboard shortcuts (`Ctrl++`/`Ctrl+-`/`Ctrl+0`/`Shift+1`/`PageDown`/`PageUp`).
 * - Exports routed cleanly through `FfiBoardSession` (`exportPdf(null)`, `exportPdf(frameId)`,
 *   `exportSvg(null)`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WhiteboardViewerScreen(
    board: ActiveBoardState,
    store: AlkemioStore,
    isTablet: Boolean,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val densityScale = density.density.toDouble().coerceAtLeast(1.0)
    val fitPaddingPx = with(density) { (if (isTablet) 48.dp else 20.dp).toPx() }

    var showOverflowMenu by remember { mutableStateOf(false) }
    var showPresenceSheet by remember { mutableStateOf(false) }
    var showFramesSheet by remember { mutableStateOf(false) }
    var showExportFrameSheet by remember { mutableStateOf(false) }
    var activeFrameIndex by remember(board.documentId) { mutableIntStateOf(-1) }

    var viewportWidthPx by remember { mutableFloatStateOf(0f) }
    var viewportHeightPx by remember { mutableFloatStateOf(0f) }
    var camera by remember(board.documentId) { mutableStateOf(BoardCameraState()) }
    var hasInitialFit by remember(board.documentId) { mutableStateOf(false) }

    fun fitRectNow(rect: BoardRect, maxAutoZoom: Double = 1.5 * densityScale) {
        if (viewportWidthPx <= 1f || viewportHeightPx <= 1f) return
        val next = BoardCameraState.fitRect(
            rect = rect,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
            paddingPx = fitPaddingPx,
            maxAutoZoom = maxAutoZoom,
        )
        camera = next
        store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
    }

    // Auto-fit entire scene once when viewport dimensions & scene bounds are first available
    LaunchedEffect(board.isLoading, board.sceneBounds, viewportWidthPx, viewportHeightPx) {
        if (!hasInitialFit && !board.isLoading && viewportWidthPx > 1f && viewportHeightPx > 1f) {
            val bounds = board.sceneBounds
            if (bounds != null && bounds.width > 0.0 && bounds.height > 0.0) {
                hasInitialFit = true
                fitRectNow(bounds, maxAutoZoom = 1.25 * densityScale)
            }
        }
    }

    // Apply incoming camera requests from Follow / fitScene / fitFrame
    LaunchedEffect(board.cameraRequestNonce, viewportWidthPx, viewportHeightPx) {
        if (board.cameraRequestNonce <= 0L) return@LaunchedEffect
        val req = board.pendingCameraRequest ?: return@LaunchedEffect
        if (viewportWidthPx <= 1f || viewportHeightPx <= 1f) return@LaunchedEffect
        when (req) {
            is BoardCameraRequest.FitRect -> fitRectNow(req.rect, maxAutoZoom = 1.5 * densityScale)
        }
    }

    fun stepFrame(delta: Int) {
        if (board.frames.isEmpty()) return
        val nextIdx = when {
            activeFrameIndex < 0 && delta >= 0 -> 0
            activeFrameIndex < 0 -> board.frames.lastIndex
            else -> (activeFrameIndex + delta + board.frames.size) % board.frames.size
        }
        activeFrameIndex = nextIdx
        val target = board.frames[nextIdx]
        store.boardFitFrame(board.documentId, target.id)
    }

    fun shareExportedFile(filename: String, mimeType: String, bytes: ByteArray) {
        scope.launch {
            val uriResult = withContext(Dispatchers.IO) {
                runCatching {
                    // Use `shared_exports` registered in `res/xml/file_paths.xml`
                    val exportDir = File(context.cacheDir, "shared_exports").apply { mkdirs() }
                    val outFile = File(exportDir, filename)
                    outFile.writeBytes(bytes)
                    FileProvider.getUriForFile(
                        context,
                        "${context.packageName}.fileprovider",
                        outFile,
                    )
                }
            }
            uriResult.onSuccess { uri ->
                runCatching {
                    val shareIntent = Intent(Intent.ACTION_SEND).apply {
                        this.type = mimeType
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    context.startActivity(Intent.createChooser(shareIntent, filename))
                }.onFailure {
                    store.boardSetStatusMessage(board.documentId, ClarityStrings.docExportFailed)
                }
            }.onFailure {
                store.boardSetStatusMessage(board.documentId, ClarityStrings.docExportFailed)
            }
        }
    }

    fun sanitizedSlug(raw: String): String =
        raw.trim().lowercase().replace(Regex("[^a-z0-9]+"), "-").trim('-').ifEmpty { "whiteboard" }

    BackHandler {
        when {
            showFramesSheet -> showFramesSheet = false
            showPresenceSheet -> showPresenceSheet = false
            showExportFrameSheet -> showExportFrameSheet = false
            board.followedClientId != null -> store.boardFollow(board.documentId, null, null)
            else -> onClose()
        }
    }

    val safeBrowserUrl = board.browserUrl?.trim()?.takeIf { isSafeHttpUrl(it) }
    val cursors = board.overlay?.cursors.orEmpty()
    val timer = board.overlay?.timer
    val isContentVisible = remember(camera, board.sceneBounds, viewportWidthPx, viewportHeightPx) {
        camera.isContentVisible(board.sceneBounds, viewportWidthPx, viewportHeightPx)
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas)
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown || event.isAltPressed || event.isMetaPressed) {
                    return@onPreviewKeyEvent false
                }
                when {
                    event.isCtrlPressed && (
                        event.key == Key.Equals ||
                            event.key == Key.Plus ||
                            event.key == Key.NumPadAdd
                        ) -> {
                        val next = camera.withZoomAtCenter(camera.zoom * 1.25, viewportWidthPx, viewportHeightPx)
                        camera = next
                        store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                        true
                    }
                    event.isCtrlPressed && (event.key == Key.Minus || event.key == Key.NumPadSubtract) -> {
                        val next = camera.withZoomAtCenter(camera.zoom / 1.25, viewportWidthPx, viewportHeightPx)
                        camera = next
                        store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                        true
                    }
                    event.isCtrlPressed && event.key == Key.Zero -> {
                        val next = camera.withZoomAtCenter(densityScale, viewportWidthPx, viewportHeightPx)
                        camera = next
                        store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                        true
                    }
                    event.isShiftPressed && !event.isCtrlPressed && event.key == Key.One -> {
                        board.sceneBounds?.let { fitRectNow(it, maxAutoZoom = 1.5 * densityScale) }
                        store.boardFitScene(board.documentId)
                        true
                    }
                    !event.isCtrlPressed && event.key == Key.PageDown -> {
                        stepFrame(+1)
                        true
                    }
                    !event.isCtrlPressed && event.key == Key.PageUp -> {
                        stepFrame(-1)
                        true
                    }
                    event.key == Key.Escape -> {
                        when {
                            board.followedClientId != null -> {
                                store.boardFollow(board.documentId, null, null)
                                true
                            }
                            else -> false
                        }
                    }
                    else -> false
                }
            },
    ) {
        // 56 dp Clarity Viewer Header
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .height(56.dp)
                .background(colors.surfaceSidebar)
                .padding(start = 4.dp, end = 6.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .minimumInteractiveComponentSize()
                    .clip(CircleShape)
                    .clickable(onClick = onClose)
                    .semantics { contentDescription = "Back" },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronLeft,
                    size = 20.dp,
                    tint = colors.accent,
                )
            }

            if (isTablet) {
                ClarityIconView(
                    icon = ClarityIcon.DocWhiteboard,
                    size = 18.dp,
                    tint = colors.accent,
                )
            }

            Text(
                text = board.title,
                style = type.rowTitle.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )

            // View-only status pill on tablet (phone shows dedicated board.view_only_phone strip below header)
            if (isTablet) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    modifier = Modifier
                        .height(28.dp)
                        .clip(CircleShape)
                        .background(colors.surfaceSelected)
                        .border(1.dp, colors.accent.copy(alpha = 0.55f), CircleShape)
                        .padding(horizontal = 9.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.DocViewOnly,
                        size = 13.dp,
                        tint = colors.textPrimary,
                    )
                    Text(
                        text = ClarityStrings.boardViewOnly,
                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                        maxLines = 1,
                    )
                }

                // Active countdown timer pill (tablet header; phone renders in the strip below)
                if (timer != null) {
                    val timerText = formatBoardTimer(timer.remainingSeconds)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .height(28.dp)
                            .clip(CircleShape)
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 9.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.BoardTimer,
                            size = 13.dp,
                            tint = if (timer.remainingSeconds == 0u) colors.danger else colors.accent,
                        )
                        Text(
                            text = timerText,
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textPrimary,
                            maxLines = 1,
                        )
                    }
                }
            }

            // Presence avatars pill (tap to Follow collaborator)
            if (cursors.isNotEmpty() && isTablet) {
                PresenceAvatarsPill(
                    cursors = cursors,
                    followedClientId = board.followedClientId,
                    onClick = { showPresenceSheet = true },
                )
            } else if (cursors.isNotEmpty()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .minimumInteractiveComponentSize()
                        .clip(CircleShape)
                        .clickable { showPresenceSheet = true }
                        .semantics { contentDescription = "Collaborators" },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.DocPeople,
                        size = 18.dp,
                        tint = if (board.followedClientId != null) colors.accent else colors.textSecondary,
                    )
                }
            }

            // Frames jumper button
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .minimumInteractiveComponentSize()
                    .clip(CircleShape)
                    .clickable { showFramesSheet = true }
                    .semantics { contentDescription = ClarityStrings.boardFrames },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.BoardFrames,
                    size = 18.dp,
                    tint = colors.textSecondary,
                )
            }

            // Overflow menu (`⋯`)
            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .minimumInteractiveComponentSize()
                        .clip(CircleShape)
                        .clickable { showOverflowMenu = true }
                        .semantics { contentDescription = "More options" },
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
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = if (isTablet) ClarityStrings.docExportPdf else ClarityStrings.boardSharePdf,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                        },
                        leadingIcon = {
                            ClarityIconView(icon = ClarityIcon.DocExport, size = 16.dp, tint = colors.textPrimary)
                        },
                        onClick = {
                            showOverflowMenu = false
                            store.boardExportPdf(board.documentId, frameId = null) { bytes ->
                                shareExportedFile("${sanitizedSlug(board.title)}.pdf", "application/pdf", bytes)
                            }
                        },
                    )
                    if (board.frames.isNotEmpty()) {
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = ClarityStrings.boardExportFramePdf,
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(icon = ClarityIcon.BoardFrame, size = 16.dp, tint = colors.textPrimary)
                            },
                            onClick = {
                                showOverflowMenu = false
                                if (board.frames.size == 1) {
                                    val frame = board.frames.first()
                                    store.boardExportPdf(board.documentId, frameId = frame.id) { bytes ->
                                        shareExportedFile(
                                            "${sanitizedSlug(board.title)}-${sanitizedSlug(frame.name)}.pdf",
                                            "application/pdf",
                                            bytes,
                                        )
                                    }
                                } else {
                                    showExportFrameSheet = true
                                }
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = ClarityStrings.boardExportSvg,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                        },
                        leadingIcon = {
                            ClarityIconView(icon = ClarityIcon.DocShare, size = 16.dp, tint = colors.textPrimary)
                        },
                        onClick = {
                            showOverflowMenu = false
                            store.boardExportSvg(board.documentId, frameId = null) { svg ->
                                shareExportedFile(
                                    "${sanitizedSlug(board.title)}.svg",
                                    "image/svg+xml",
                                    svg.toByteArray(Charsets.UTF_8),
                                )
                            }
                        },
                    )
                    if (safeBrowserUrl != null) {
                        HorizontalDivider(color = colors.separator)
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = ClarityStrings.feedOpenInBrowserAction,
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(
                                    icon = ClarityIcon.MessageExternalLink,
                                    size = 16.dp,
                                    tint = colors.textPrimary,
                                )
                            },
                            onClick = {
                                showOverflowMenu = false
                                openSafeBrowserUrl(context, safeBrowserUrl)
                            },
                        )
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = ClarityStrings.feedCopyLink,
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(icon = ClarityIcon.MessageLink, size = 16.dp, tint = colors.textPrimary)
                            },
                            onClick = {
                                showOverflowMenu = false
                                clipboard.setText(AnnotatedString(safeBrowserUrl))
                            },
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        // Compact phone view-only hint banner (board.view_only_phone) + active countdown timer
        if (!isTablet) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceRaised)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.DocViewOnly,
                    size = 15.dp,
                    tint = colors.textSecondary,
                )
                Text(
                    text = ClarityStrings.boardViewOnlyPhone,
                    style = type.caption,
                    color = colors.textPrimary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (timer != null) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .height(26.dp)
                            .clip(CircleShape)
                            .background(colors.surfaceCanvas)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 8.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.BoardTimer,
                            size = 12.dp,
                            tint = if (timer.remainingSeconds == 0u) colors.danger else colors.accent,
                        )
                        Text(
                            text = formatBoardTimer(timer.remainingSeconds),
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textPrimary,
                            maxLines = 1,
                        )
                    }
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        // Active Following Banner
        if (board.followedClientId != null) {
            val followLabel = ClarityStrings.boardFollowing.replace(
                "{name}",
                board.followedName?.takeIf { it.isNotBlank() } ?: "Collaborator",
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceSelected)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 6.dp),
            ) {
                ClarityIconView(icon = ClarityIcon.DocFollow, size = 15.dp, tint = colors.textPrimary)
                Text(
                    text = followLabel,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = { store.boardFollow(board.documentId, null, null) }) {
                    Text(
                        text = ClarityStrings.boardStopFollowing,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                    )
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        // Connection / Status Banner
        val bannerText = board.statusMessage ?: when (board.status.banner) {
            CollabBanner.OFFLINE -> ClarityStrings.docBannerOffline
            CollabBanner.UNAVAILABLE -> ClarityStrings.docBannerUnavailable
            CollabBanner.DOCUMENT_DELETED -> ClarityStrings.docBannerDeleted
            CollabBanner.ROOM_FULL -> ClarityStrings.docBannerFull
            else -> if (board.status.phase == CollabPhase.RECONNECTING) {
                ClarityStrings.docStatusReconnecting
            } else {
                null
            }
        }
        if (!bannerText.isNullOrBlank()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceRaised)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
            ) {
                ClarityIconView(icon = ClarityIcon.StatusAlert, size = 16.dp, tint = colors.warning)
                Text(
                    text = bannerText,
                    style = type.caption,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                if (board.status.banner == CollabBanner.OFFLINE || board.status.banner == CollabBanner.UNAVAILABLE) {
                    TextButton(onClick = { store.boardRetry(board.documentId) }) {
                        Text(
                            text = ClarityStrings.actionRetry,
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.accent,
                        )
                    }
                } else {
                    TextButton(onClick = { store.boardClearStatusMessage(board.documentId) }) {
                        Text(text = "Dismiss", style = type.caption, color = colors.textSecondary)
                    }
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        // Main Canvas Viewport + Floating Zoom HUD
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            WhiteboardCanvas(
                backgroundColor = board.backgroundColor,
                itemsById = board.itemsById,
                order = board.order,
                frames = board.frames,
                overlay = board.overlay,
                resolvedAssetPaths = board.resolvedAssetPaths,
                reactions = board.reactions,
                camera = camera,
                sceneBounds = board.sceneBounds,
                onCameraChange = { nextCamera, userInitiated ->
                    camera = nextCamera
                    if (userInitiated && board.followedClientId != null) {
                        store.boardFollow(board.documentId, null, null)
                    }
                    if (viewportWidthPx > 1f && viewportHeightPx > 1f) {
                        store.boardSetViewport(
                            board.documentId,
                            nextCamera.visibleSceneRect(viewportWidthPx, viewportHeightPx),
                        )
                    }
                },
                onViewportSizeChange = { w, h ->
                    viewportWidthPx = w
                    viewportHeightPx = h
                },
                modifier = Modifier.fillMaxSize(),
            )

            if (board.isLoading) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .fillMaxSize()
                        .background(colors.surfaceCanvas.copy(alpha = 0.72f)),
                ) {
                    CircularProgressIndicator(color = colors.accent, strokeWidth = 2.5.dp)
                }
            }

            // "Scroll back to content" floating pill when panned completely off-scene
            if (!board.isLoading && !isContentVisible && board.sceneBounds != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(bottom = 72.dp)
                        .shadow(4.dp, CircleShape)
                        .clip(CircleShape)
                        .background(colors.accent)
                        .clickable {
                            board.sceneBounds?.let { fitRectNow(it, maxAutoZoom = 1.25 * densityScale) }
                            store.boardFitScene(board.documentId)
                        }
                        .padding(horizontal = 14.dp, vertical = 9.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.BoardFit, size = 15.dp, tint = colors.textOnAccent)
                    Text(
                        text = ClarityStrings.boardScrollToContent,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textOnAccent,
                    )
                }
            }

            // Floating Zoom HUD (bottom-right)
            FloatingZoomHud(
                zoomPercent = (camera.zoom / densityScale * 100.0).roundToInt().coerceIn(10, 1000),
                onZoomOut = {
                    val next = camera.withZoomAtCenter(camera.zoom / 1.25, viewportWidthPx, viewportHeightPx)
                    camera = next
                    store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                },
                onResetZoom = {
                    val next = camera.withZoomAtCenter(densityScale, viewportWidthPx, viewportHeightPx)
                    camera = next
                    store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                },
                onZoomIn = {
                    val next = camera.withZoomAtCenter(camera.zoom * 1.25, viewportWidthPx, viewportHeightPx)
                    camera = next
                    store.boardSetViewport(board.documentId, next.visibleSceneRect(viewportWidthPx, viewportHeightPx))
                },
                onZoomToFit = {
                    board.sceneBounds?.let { fitRectNow(it, maxAutoZoom = 1.25 * densityScale) }
                    store.boardFitScene(board.documentId)
                },
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(ClaritySpace.s16.dp),
            )
        }
    }

    // Collaborators & Follow Sheet
    if (showPresenceSheet) {
        ModalBottomSheet(
            onDismissRequest = { showPresenceSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
            ) {
                Text(
                    text = "Collaborators (${cursors.size})",
                    style = type.title,
                    color = colors.textPrimary,
                )
                HorizontalDivider(color = colors.separator)
                if (cursors.isEmpty()) {
                    Text(
                        text = "No other collaborators currently active.",
                        style = type.secondary,
                        color = colors.textSecondary,
                        modifier = Modifier.padding(vertical = 12.dp),
                    )
                } else {
                    cursors.forEach { cursor ->
                        val isFollowed = board.followedClientId == cursor.clientId
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                                .background(if (isFollowed) colors.surfaceSelected else colors.surfaceCanvas)
                                .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                        ) {
                            val badgeArgb = parseBoardColor(cursor.color, 0xFF0B7285.toInt())
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(32.dp)
                                    .clip(CircleShape)
                                    .background(Color(badgeArgb)),
                            ) {
                                Text(
                                    text = cursorMonogram(cursor.displayName),
                                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                    color = Color(bestContrastTextArgb(badgeArgb)),
                                )
                            }
                            Text(
                                text = cursor.displayName.ifBlank { "Collaborator" },
                                style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                                color = colors.textPrimary,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(
                                onClick = {
                                    if (isFollowed) {
                                        store.boardFollow(board.documentId, null, null)
                                    } else {
                                        store.boardFollow(board.documentId, cursor.clientId, cursor.displayName)
                                    }
                                    showPresenceSheet = false
                                },
                            ) {
                                Text(
                                    text = if (isFollowed) {
                                        ClarityStrings.boardStopFollowing
                                    } else {
                                        ClarityStrings.boardFollow.replace("{name}", cursor.displayName.ifBlank { "User" })
                                    },
                                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                    color = if (isFollowed) colors.textPrimary else colors.accent,
                                )
                            }
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
        }
    }

    // Frames Jumper Sheet
    if (showFramesSheet) {
        ModalBottomSheet(
            onDismissRequest = { showFramesSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
            ) {
                Text(
                    text = ClarityStrings.boardFrames,
                    style = type.title,
                    color = colors.textPrimary,
                )
                HorizontalDivider(color = colors.separator)
                if (board.frames.isEmpty()) {
                    Text(
                        text = ClarityStrings.boardFramesEmpty,
                        style = type.secondary,
                        color = colors.textSecondary,
                        modifier = Modifier.padding(vertical = 16.dp),
                    )
                } else {
                    LazyColumn(
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        itemsIndexed(board.frames, key = { _, f -> f.id }) { idx, frame ->
                            FrameListRow(
                                frame = frame,
                                onJump = {
                                    activeFrameIndex = idx
                                    store.boardFitFrame(board.documentId, frame.id)
                                    showFramesSheet = false
                                },
                                onExportPdf = {
                                    showFramesSheet = false
                                    store.boardExportPdf(board.documentId, frameId = frame.id) { bytes ->
                                        shareExportedFile(
                                            "${sanitizedSlug(board.title)}-${sanitizedSlug(frame.name)}.pdf",
                                            "application/pdf",
                                            bytes,
                                        )
                                    }
                                },
                            )
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
        }
    }

    // Export Frame as PDF picker sheet (when board has multiple frames)
    if (showExportFrameSheet) {
        ModalBottomSheet(
            onDismissRequest = { showExportFrameSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
            ) {
                Text(
                    text = ClarityStrings.boardExportFramePdf,
                    style = type.title,
                    color = colors.textPrimary,
                )
                HorizontalDivider(color = colors.separator)
                board.frames.forEach { frame ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(colors.surfaceCanvas)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
                            .clickable {
                                showExportFrameSheet = false
                                store.boardExportPdf(board.documentId, frameId = frame.id) { bytes ->
                                    shareExportedFile(
                                        "${sanitizedSlug(board.title)}-${sanitizedSlug(frame.name)}.pdf",
                                        "application/pdf",
                                        bytes,
                                    )
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.BoardFrame, size = 16.dp, tint = colors.accent)
                        Text(
                            text = frame.name.ifBlank { "Frame" },
                            style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                            color = colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        ClarityIconView(icon = ClarityIcon.DocExport, size = 16.dp, tint = colors.textSecondary)
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
        }
    }
}

@Composable
private fun PresenceAvatarsPill(
    cursors: List<BoardCursor>,
    followedClientId: ULong?,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shown = cursors.take(3)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .height(28.dp)
            .clip(CircleShape)
            .background(if (followedClientId != null) colors.surfaceSelected else colors.surfaceRaised)
            .border(
                width = 1.dp,
                color = if (followedClientId != null) colors.accent.copy(alpha = 0.55f) else colors.separator,
                shape = CircleShape,
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 7.dp),
    ) {
        Box(
            modifier = Modifier.width((20 + (shown.size - 1).coerceAtLeast(0) * 13).dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            shown.forEachIndexed { idx, cursor ->
                val bgArgb = parseBoardColor(cursor.color, 0xFF0B7285.toInt())
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .offset(x = (idx * 13).dp)
                        .size(20.dp)
                        .clip(CircleShape)
                        .background(Color(bgArgb))
                        .border(1.5.dp, colors.surfaceSidebar, CircleShape),
                ) {
                    Text(
                        text = cursorMonogram(cursor.displayName),
                        style = type.badge.copy(fontWeight = FontWeight.Bold),
                        color = Color(bestContrastTextArgb(bgArgb)),
                        maxLines = 1,
                    )
                }
            }
        }
        Text(
            text = cursors.size.toString(),
            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
            color = colors.textPrimary,
        )
    }
}

@Composable
private fun FloatingZoomHud(
    zoomPercent: Int,
    onZoomOut: () -> Unit,
    onResetZoom: () -> Unit,
    onZoomIn: () -> Unit,
    onZoomToFit: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .shadow(4.dp, shape)
            .clip(shape)
            .background(colors.surfaceOverlay)
            .border(1.dp, colors.separator, shape)
            .padding(horizontal = 4.dp, vertical = 2.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onZoomOut)
                .semantics { contentDescription = ClarityStrings.boardZoomOut },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionMinus, size = 16.dp, tint = colors.textPrimary)
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .height(36.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onResetZoom)
                .semantics { contentDescription = ClarityStrings.boardZoomReset }
                .padding(horizontal = 8.dp),
        ) {
            Text(
                text = "$zoomPercent%",
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
            )
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onZoomIn)
                .semantics { contentDescription = ClarityStrings.boardZoomIn },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionPlus, size = 16.dp, tint = colors.textPrimary)
        }
        Spacer(Modifier.width(2.dp))
        Box(
            modifier = Modifier
                .width(1.dp)
                .height(20.dp)
                .background(colors.separator),
        )
        Spacer(Modifier.width(2.dp))
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onZoomToFit)
                .semantics { contentDescription = ClarityStrings.boardZoomFit },
        ) {
            ClarityIconView(icon = ClarityIcon.BoardFit, size = 16.dp, tint = colors.textPrimary)
        }
    }
}

@Composable
private fun FrameListRow(
    frame: BoardFrameInfo,
    onJump: () -> Unit,
    onExportPdf: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
            .clickable(onClick = onJump)
            .padding(start = 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
    ) {
        ClarityIconView(icon = ClarityIcon.BoardFrame, size = 16.dp, tint = colors.accent)
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = frame.name.ifBlank { "Frame" },
                style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = "${frame.width.roundToInt()} × ${frame.height.roundToInt()}",
                style = type.badge,
                color = colors.textSecondary,
            )
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .minimumInteractiveComponentSize()
                .clip(CircleShape)
                .clickable(onClick = onExportPdf)
                .semantics { contentDescription = ClarityStrings.boardExportFramePdf },
        ) {
            ClarityIconView(icon = ClarityIcon.DocExport, size = 16.dp, tint = colors.textSecondary)
        }
    }
}

internal fun formatBoardTimer(remainingSeconds: UInt): String {
    if (remainingSeconds == 0u) return ClarityStrings.boardTimerDone
    val mins = remainingSeconds / 60u
    val secs = remainingSeconds % 60u
    return "%02d:%02d".format(mins.toInt(), secs.toInt())
}

private fun cursorMonogram(name: String): String {
    val parts = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
    return when {
        parts.size >= 2 -> "${parts[0].first().uppercaseChar()}${parts[1].first().uppercaseChar()}"
        parts.size == 1 -> parts[0].take(2).uppercase()
        else -> "?"
    }
}
