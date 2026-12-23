package io.alkem.messenger.ui.media

import android.widget.MediaController
import android.widget.Toast
import android.widget.VideoView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import coil.compose.AsyncImage
import io.alkem.messenger.core.MediaLightboxState
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.ui.timeline.rememberTestOnlySyncDecodedImage
import kotlinx.coroutines.launch
import uniffi.alkemio_ffi.FfiMediaKind
import uniffi.alkemio_ffi.FfiTimelineItem
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

private fun isVideoTimelineItem(item: FfiTimelineItem?): Boolean {
    if (item == null) return false
    return item.mediaKind == FfiMediaKind.VIDEO ||
        item.mediaMimeType?.startsWith("video/", ignoreCase = true) == true
}

/**
 * Full-screen Clarity Media Lightbox:
 * - Pinch-to-zoom (`100%`–`800%`) + pan when zoomed
 * - Double-tap `Fit` (`1×`) ↔ `2.5×`
 * - Vertical drag-to-dismiss when at `1×`
 * - Swipe gallery across room media (`HorizontalPager`)
 * - Save to `MediaStore` + native `FileProvider` Share
 */
@Composable
fun MediaLightboxOverlay(
    state: MediaLightboxState,
    mediaPathCache: Map<String, String>,
    onPageChanged: (Int) -> Unit,
    onRequestMedia: (mxcUri: String, roomId: String) -> Unit,
    onDismiss: () -> Unit,
) {
    BackHandler(onBack = onDismiss)

    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    val pagerState = rememberPagerState(
        initialPage = state.currentIndex.coerceIn(0, (state.items.size - 1).coerceAtLeast(0)),
        pageCount = { state.items.size.coerceAtLeast(1) },
    )

    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    var dragDismissY by remember { mutableFloatStateOf(0f) }
    var showHud by remember { mutableStateOf(true) }

    LaunchedEffect(pagerState.currentPage) {
        scale = 1f
        offset = Offset.Zero
        dragDismissY = 0f
        onPageChanged(pagerState.currentPage)
        val item = state.items.getOrNull(pagerState.currentPage)
        val mxc = item?.mediaMxcUri
        if (item != null && !mxc.isNullOrBlank()) {
            onRequestMedia(mxc, item.roomId)
        }
    }

    val activeItem = state.items.getOrNull(pagerState.currentPage)
    val activeLocalPath = activeItem?.mediaMxcUri?.let { mediaPathCache[it] }
    val activeIsVideo = isVideoTimelineItem(activeItem)
    val bgAlpha = (1f - (abs(dragDismissY) / 500f)).coerceIn(0.35f, 1f)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(colors.surfaceStage.copy(alpha = bgAlpha)),
    ) {
        HorizontalPager(
            state = pagerState,
            userScrollEnabled = scale <= 1.02f,
            modifier = Modifier.fillMaxSize(),
        ) { page ->
            val item = state.items.getOrNull(page)
            val localPath = item?.mediaMxcUri?.let { mediaPathCache[it] }
            val pageIsVideo = isVideoTimelineItem(item)

            if (pageIsVideo) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.fillMaxSize(),
                ) {
                    if (!localPath.isNullOrBlank()) {
                        LightboxVideoPlayer(
                            localPath = localPath,
                            filename = item?.mediaFilename,
                            mimeType = item?.mediaMimeType,
                            isActivePage = page == pagerState.currentPage,
                            onOpenExternal = {
                                scope.launch {
                                    MediaFileHelper.openWithExternalViewer(
                                        context = context,
                                        localFile = File(localPath),
                                        mimeType = item?.mediaMimeType ?: "video/*",
                                        preferredFilename = item?.mediaFilename,
                                    )
                                }
                            },
                            onShare = {
                                scope.launch {
                                    MediaFileHelper.shareFile(
                                        context = context,
                                        localFile = File(localPath),
                                        mimeType = item?.mediaMimeType ?: "video/*",
                                        preferredFilename = item?.mediaFilename,
                                    )
                                }
                            },
                        )
                    } else {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            CircularProgressIndicator(
                                color = Color.White,
                                strokeWidth = 2.dp,
                                modifier = Modifier.size(28.dp),
                            )
                            Text(
                                text = item?.mediaFilename ?: "Loading video…",
                                style = type.secondary,
                                color = Color.White.copy(alpha = 0.85f),
                            )
                        }
                    }
                }
            } else {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .fillMaxSize()
                        .offset { IntOffset(0, if (page == pagerState.currentPage) dragDismissY.roundToInt() else 0) }
                        .pointerInput(page) {
                            detectTapGestures(
                                onTap = { showHud = !showHud },
                                onDoubleTap = {
                                    if (scale > 1.1f) {
                                        scale = 1f
                                        offset = Offset.Zero
                                    } else {
                                        scale = 2.5f
                                    }
                                },
                            )
                        }
                        .pointerInput(page) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                val nextScale = (scale * zoom).coerceIn(1f, 8f)
                                scale = nextScale
                                offset = if (nextScale > 1.02f) {
                                    offset + pan
                                } else {
                                    Offset.Zero
                                }
                            }
                        }
                        .then(
                            if (scale <= 1.02f) {
                                Modifier.pointerInput(page) {
                                    detectVerticalDragGestures(
                                        onDragEnd = {
                                            if (abs(dragDismissY) > 160f) {
                                                onDismiss()
                                            } else {
                                                dragDismissY = 0f
                                            }
                                        },
                                        onDragCancel = { dragDismissY = 0f },
                                        onVerticalDrag = { _, dragAmount ->
                                            dragDismissY += dragAmount
                                        },
                                    )
                                }
                            } else {
                                Modifier
                            },
                        ),
                ) {
                    val testSyncBitmap = rememberTestOnlySyncDecodedImage(localPath = localPath, maxDimPx = 2048)
                    if (testSyncBitmap != null) {
                        Image(
                            bitmap = testSyncBitmap,
                            contentDescription = item?.mediaFilename ?: "Media preview",
                            contentScale = ContentScale.Fit,
                            modifier = Modifier
                                .fillMaxSize()
                                .graphicsLayer(
                                    scaleX = scale,
                                    scaleY = scale,
                                    translationX = offset.x,
                                    translationY = offset.y,
                                ),
                        )
                    } else if (!localPath.isNullOrBlank()) {
                        AsyncImage(
                            model = File(localPath),
                            contentDescription = item?.mediaFilename ?: "Media preview",
                            contentScale = ContentScale.Fit,
                            modifier = Modifier
                                .fillMaxSize()
                                .graphicsLayer(
                                    scaleX = scale,
                                    scaleY = scale,
                                    translationX = offset.x,
                                    translationY = offset.y,
                                ),
                        )
                    } else {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            CircularProgressIndicator(
                                color = Color.White,
                                strokeWidth = 2.dp,
                                modifier = Modifier.size(28.dp),
                            )
                            Text(
                                text = item?.mediaFilename ?: ClarityStrings.mediaLoadError,
                                style = type.secondary,
                                color = Color.White.copy(alpha = 0.85f),
                            )
                        }
                    }
                }
            }
        }

        // Top & Bottom Translucent HUD
        if (showHud || activeIsVideo) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .fillMaxWidth()
                    .background(colors.surfaceHud)
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onDismiss),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 20.dp,
                        tint = Color.White,
                        contentDescription = ClarityStrings.inspectorClose,
                    )
                }

                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = activeItem?.mediaFilename ?: activeItem?.senderName ?: "Media",
                        style = type.rowTitle,
                        color = Color.White,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (state.items.size > 1) {
                        Text(
                            text = ClarityStrings.mediaPositionCounter
                                .replace("{index}", (pagerState.currentPage + 1).toString())
                                .replace("{total}", state.items.size.toString()),
                            style = type.caption,
                            color = Color.White.copy(alpha = 0.75f),
                        )
                    }
                }

                if (!activeLocalPath.isNullOrBlank()) {
                    val currentMediaItem = activeItem ?: return@Row
                    if (activeIsVideo) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(44.dp)
                                .clip(CircleShape)
                                .clickable {
                                    scope.launch {
                                        MediaFileHelper.openWithExternalViewer(
                                            context = context,
                                            localFile = File(activeLocalPath),
                                            mimeType = currentMediaItem.mediaMimeType ?: "video/*",
                                            preferredFilename = currentMediaItem.mediaFilename,
                                        )
                                    }
                                },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.MessageExternalLink,
                                size = 20.dp,
                                tint = Color.White,
                                contentDescription = "Open in external player",
                            )
                        }
                    }
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .clickable {
                                scope.launch {
                                    val resolved = MediaFileHelper.resolveAttachmentMetadata(
                                        displayName = currentMediaItem.mediaFilename,
                                        resolverMime = currentMediaItem.mediaMimeType
                                            ?: if (activeIsVideo) "video/*" else "image/*",
                                        fallbackPrefix = if (activeIsVideo) "alkemio-video" else "alkemio-media",
                                    )
                                    val saved = MediaFileHelper.saveMediaToGallery(
                                        context = context,
                                        localFile = File(activeLocalPath),
                                        filename = resolved.filename,
                                        mimeType = resolved.mimeType,
                                    )
                                    Toast.makeText(
                                        context,
                                        if (saved) "Saved to gallery" else "Couldn't save media",
                                        Toast.LENGTH_SHORT,
                                    ).show()
                                }
                            },
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.MediaDownload,
                            size = 20.dp,
                            tint = Color.White,
                            contentDescription = ClarityStrings.mediaSave,
                        )
                    }
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .clickable {
                                scope.launch {
                                    MediaFileHelper.shareFile(
                                        context = context,
                                        localFile = File(activeLocalPath),
                                        mimeType = currentMediaItem.mediaMimeType
                                            ?: if (activeIsVideo) "video/*" else "image/*",
                                        preferredFilename = currentMediaItem.mediaFilename,
                                    )
                                }
                            },
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.MediaShare,
                            size = 20.dp,
                            tint = Color.White,
                            contentDescription = ClarityStrings.mediaShare,
                        )
                    }
                }
            }

            // Bottom Zoom Controls (images only — video pages use native MediaController)
            if (!activeIsVideo) {
                Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 18.dp)
                    .clip(RoundedCornerShape(24.dp))
                    .background(colors.surfaceHud)
                    .padding(horizontal = 14.dp, vertical = 6.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .clickable {
                            scale = (scale / 1.5f).coerceAtLeast(1f)
                            if (scale <= 1.02f) offset = Offset.Zero
                        },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.MediaZoomOut,
                        size = 18.dp,
                        tint = Color.White,
                        contentDescription = ClarityStrings.mediaZoomOut,
                    )
                }

                Text(
                    text = if (scale <= 1.02f) ClarityStrings.mediaFit else "${(scale * 100).roundToInt()}%",
                    style = type.caption,
                    color = Color.White,
                    modifier = Modifier
                        .clip(CircleShape)
                        .clickable {
                            scale = 1f
                            offset = Offset.Zero
                        }
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                )

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .clickable {
                            scale = (scale * 1.5f).coerceAtMost(8f)
                        },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.MediaZoomIn,
                        size = 18.dp,
                        tint = Color.White,
                        contentDescription = ClarityStrings.mediaZoomIn,
                    )
                }
            }
            }
        }
    }
}

@Composable
private fun LightboxVideoPlayer(
    localPath: String,
    filename: String?,
    mimeType: String?,
    isActivePage: Boolean,
    onOpenExternal: () -> Unit,
    onShare: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val latestIsActivePage by rememberUpdatedState(isActivePage)

    var playableFile by remember(localPath) { mutableStateOf<File?>(null) }
    var isPreparing by remember(localPath) { mutableStateOf(true) }
    var isPrepared by remember(localPath) { mutableStateOf(false) }
    var hasAutoStartedForActive by remember(localPath) { mutableStateOf(false) }
    var playbackFailed by remember(localPath) { mutableStateOf(false) }
    var videoViewRef by remember(localPath) { mutableStateOf<VideoView?>(null) }

    LaunchedEffect(localPath, filename, mimeType) {
        isPreparing = true
        isPrepared = false
        hasAutoStartedForActive = false
        playbackFailed = false
        val prepared = MediaFileHelper.preparePlayableVideoFile(
            context = context,
            source = File(localPath),
            filename = filename,
            mimeType = mimeType,
        )
        playableFile = prepared
        if (prepared == null) {
            isPreparing = false
            playbackFailed = true
        }
    }

    LaunchedEffect(isActivePage) {
        if (!isActivePage) {
            hasAutoStartedForActive = false
        }
    }

    DisposableEffect(localPath) {
        onDispose {
            runCatching { videoViewRef?.stopPlayback() }
            videoViewRef = null
        }
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .padding(top = 72.dp, bottom = 24.dp),
    ) {
        val file = playableFile
        if (playbackFailed) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .padding(horizontal = 28.dp)
                    .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                    .background(colors.surfaceHud)
                    .border(1.dp, Color.White.copy(alpha = 0.14f), RoundedCornerShape(ClarityRadius.r14.dp))
                    .padding(24.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(56.dp)
                        .clip(CircleShape)
                        .background(colors.accent.copy(alpha = 0.2f)),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ComposerVideo,
                        size = 26.dp,
                        tint = Color.White,
                    )
                }
                Text(
                    text = filename?.takeIf { it.isNotBlank() } ?: "Video",
                    style = type.title,
                    color = Color.White,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    textAlign = TextAlign.Center,
                )
                Text(
                    text = "This video format can't be played inline on this device.",
                    style = type.secondary,
                    color = Color.White.copy(alpha = 0.78f),
                    textAlign = TextAlign.Center,
                )
                Spacer(Modifier.height(4.dp))
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(colors.accent)
                            .clickable(onClick = onOpenExternal)
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.MessageExternalLink,
                            size = 16.dp,
                            tint = colors.textOnAccent,
                        )
                        Text(
                            text = "Open in Video Player",
                            style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textOnAccent,
                        )
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(Color.White.copy(alpha = 0.14f))
                            .clickable(onClick = onShare)
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.MediaShare,
                            size = 16.dp,
                            tint = Color.White,
                        )
                        Text(
                            text = ClarityStrings.mediaShare,
                            style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                            color = Color.White,
                        )
                    }
                }
            }
        } else if (file != null) {
            key(file.absolutePath) {
                AndroidView(
                    factory = { ctx ->
                        VideoView(ctx).apply {
                            val controller = MediaController(ctx)
                            controller.setAnchorView(this)
                            setMediaController(controller)
                            setOnPreparedListener { mp ->
                                isPreparing = false
                                isPrepared = true
                                mp.isLooping = false
                                if (latestIsActivePage && !hasAutoStartedForActive) {
                                    hasAutoStartedForActive = true
                                    start()
                                }
                            }
                            setOnErrorListener { _, _, _ ->
                                isPreparing = false
                                isPrepared = false
                                playbackFailed = true
                                true
                            }
                            setVideoPath(file.absolutePath)
                            videoViewRef = this
                        }
                    },
                    update = { view ->
                        if (!latestIsActivePage) {
                            if (view.isPlaying) {
                                view.pause()
                            }
                        } else if (isPrepared && !playbackFailed && !hasAutoStartedForActive && !view.isPlaying) {
                            hasAutoStartedForActive = true
                            view.start()
                        }
                    },
                    onRelease = { view ->
                        runCatching { view.stopPlayback() }
                    },
                    modifier = Modifier.fillMaxSize(),
                )
            }
            if (isPreparing) {
                CircularProgressIndicator(
                    color = Color.White,
                    strokeWidth = 2.dp,
                    modifier = Modifier.size(28.dp),
                )
            }
        } else {
            CircularProgressIndicator(
                color = Color.White,
                strokeWidth = 2.dp,
                modifier = Modifier.size(28.dp),
            )
        }
    }
}
