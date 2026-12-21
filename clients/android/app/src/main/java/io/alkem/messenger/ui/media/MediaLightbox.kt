package io.alkem.messenger.ui.media

import android.graphics.BitmapFactory
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import io.alkem.messenger.core.MediaLightboxState
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.platform.MediaFileHelper
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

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
                val decodedBitmap = remember(localPath) {
                    if (!localPath.isNullOrBlank() && File(localPath).exists()) {
                        runCatching {
                            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                            BitmapFactory.decodeFile(localPath, opts)
                            val maxSide = maxOf(opts.outWidth, opts.outHeight)
                            var sample = 1
                            while (maxSide / sample > 2048) sample *= 2
                            BitmapFactory.decodeFile(
                                localPath,
                                BitmapFactory.Options().apply { inSampleSize = sample },
                            )?.asImageBitmap()
                        }.getOrNull()
                    } else {
                        null
                    }
                }
                if (decodedBitmap != null) {
                    Image(
                        bitmap = decodedBitmap,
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
                } else if (!localPath.isNullOrBlank() && File(localPath).exists()) {
                    AsyncImage(
                        model = File(localPath),
                        contentDescription = item.mediaFilename ?: "Media preview",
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

        // Top & Bottom Translucent HUD
        if (showHud) {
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
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .clickable {
                                scope.launch {
                                    val saved = MediaFileHelper.saveImageToGallery(
                                        context = context,
                                        localFile = File(activeLocalPath),
                                        filename = currentMediaItem.mediaFilename ?: "alkemio-media.png",
                                        mimeType = currentMediaItem.mediaMimeType ?: "image/png",
                                    )
                                    Toast.makeText(
                                        context,
                                        if (saved) "Saved to Photos" else "Couldn't save media",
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
                                MediaFileHelper.shareFile(
                                    context = context,
                                    localFile = File(activeLocalPath),
                                    mimeType = currentMediaItem.mediaMimeType ?: "image/*",
                                )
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

            // Bottom Zoom Controls (Fit / 100%–800% / Zoom In / Zoom Out)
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
