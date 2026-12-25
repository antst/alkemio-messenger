package io.alkem.messenger.ui.timeline

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.util.LruCache
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import io.alkem.messenger.core.MediaTransferState
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.platform.AudioPlaybackState
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.platform.ShareFileResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiUrlPreview
import java.io.File

/**
 * Controls local image decoding strategy. Production ALWAYS uses a single async loader (Coil
 * [AsyncImage]) so thumbnails never decode twice or flicker; Robolectric visual-QA tests may opt
 * into synchronous local decode so single-frame headless Skia screenshots are deterministic.
 */
object LocalImageDecodePolicy {
    @Volatile
    var allowSynchronousDecodeForTests: Boolean = false
}

@Composable
fun rememberTestOnlySyncDecodedImage(
    localPath: String?,
    maxDimPx: Int,
): ImageBitmap? {
    if (localPath.isNullOrBlank() || !LocalImageDecodePolicy.allowSynchronousDecodeForTests) return null
    return remember(localPath, maxDimPx) {
        decodeSampledBitmap(localPath, maxDimPx)?.asImageBitmap()
    }
}

@Composable
fun InlineImageCard(
    item: FfiTimelineItem,
    localPath: String?,
    transfer: MediaTransferState?,
    isInsideOwnPanel: Boolean,
    onRequestMedia: () -> Unit,
    onOpenLightbox: () -> Unit,
    onCancelTransfer: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised

    LaunchedEffect(item.mediaMxcUri) {
        if (localPath == null && !item.mediaMxcUri.isNullOrBlank()) {
            onRequestMedia()
        }
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .widthIn(max = 320.dp)
            .fillMaxWidth()
            .heightIn(min = 150.dp, max = 260.dp)
            .clip(shape)
            .background(cardBg)
            .border(1.dp, colors.separator, shape)
            .clickable(onClick = onOpenLightbox),
    ) {
        val testSyncBitmap = rememberTestOnlySyncDecodedImage(localPath = localPath, maxDimPx = 1024)
        if (testSyncBitmap != null) {
            Image(
                bitmap = testSyncBitmap,
                contentDescription = item.mediaFilename ?: "Image attachment",
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxWidth().height(200.dp),
            )
        } else if (!localPath.isNullOrBlank()) {
            AsyncImage(
                model = File(localPath),
                contentDescription = item.mediaFilename ?: "Image attachment",
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxWidth().height(200.dp),
            )
        } else {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(16.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerImage,
                    size = 28.dp,
                    tint = colors.accent,
                )
                Text(
                    text = item.mediaFilename ?: "Image",
                    style = ClarityTheme.typography.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (transfer != null) {
                    val frac = transfer.fraction
                    if (frac != null) {
                        LinearProgressIndicator(
                            progress = { frac },
                            color = colors.accent,
                            modifier = Modifier.width(120.dp),
                        )
                    } else {
                        CircularProgressIndicator(
                            color = colors.accent,
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Text(
                        text = ClarityStrings.signinCancel,
                        style = ClarityTheme.typography.badge,
                        color = colors.danger,
                        modifier = Modifier.clickable { onCancelTransfer(transfer.transferId) },
                    )
                }
            }
        }
    }
}

internal object VideoPosterCache {
    const val MAX_POSTER_DIM_PX = 512
    private const val MAX_CACHE_KIB = 8 * 1024 // 8 MiB bounded poster cache

    private val cache = object : LruCache<String, Bitmap>(MAX_CACHE_KIB) {
        override fun sizeOf(key: String, value: Bitmap): Int =
            (value.allocationByteCount / 1024).coerceAtLeast(1)
    }

    fun get(path: String): Bitmap? = cache.get(path)?.takeUnless { it.isRecycled }

    fun put(path: String, bitmap: Bitmap) {
        if (!bitmap.isRecycled) {
            cache.put(path, bitmap)
        }
    }

    fun clear() {
        cache.evictAll()
    }
}

internal fun scalePosterBitmap(bitmap: Bitmap, maxDimPx: Int = VideoPosterCache.MAX_POSTER_DIM_PX): Bitmap {
    if (maxDimPx <= 0) return bitmap
    val w = bitmap.width
    val h = bitmap.height
    if (w <= maxDimPx && h <= maxDimPx) return bitmap
    val scale = maxDimPx.toFloat() / maxOf(w, h).toFloat()
    val targetW = (w * scale).toInt().coerceAtLeast(1)
    val targetH = (h * scale).toInt().coerceAtLeast(1)
    val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
    if (scaled !== bitmap) {
        bitmap.recycle()
    }
    return scaled
}

@Composable
fun InlineVideoCard(
    item: FfiTimelineItem,
    localPath: String?,
    transfer: MediaTransferState?,
    isInsideOwnPanel: Boolean,
    onRequestMedia: () -> Unit,
    onOpenLightbox: () -> Unit,
    onCancelTransfer: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised

    // Tap-to-load: NEVER auto-download full videos while scrolling the timeline.
    // Only extract & cache a bounded poster bitmap when a local file is already cached.
    var posterBitmap by remember(localPath) {
        mutableStateOf(localPath?.let { VideoPosterCache.get(it)?.asImageBitmap() })
    }
    LaunchedEffect(localPath) {
        posterBitmap = if (localPath.isNullOrBlank()) {
            null
        } else {
            VideoPosterCache.get(localPath)?.asImageBitmap()
                ?: withContext(Dispatchers.IO) {
                    extractVideoPosterBitmap(localPath)?.asImageBitmap()
                }
        }
    }

    val durationLabel = item.mediaDurationMs?.takeIf { it > 0u }?.let { formatDurationMs(it.toLong()) }
    val sizeLabel = item.mediaSizeBytes?.let { MediaFileHelper.formatFileSize(it.toLong()) }
    val meta = listOfNotNull(durationLabel, sizeLabel).joinToString(" · ")
    val metadataLine = listOfNotNull(
        item.mediaFilename?.takeIf { it.isNotBlank() } ?: "Video",
        meta.takeIf { it.isNotBlank() },
    ).joinToString(" · ")

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .widthIn(max = 320.dp)
            .fillMaxWidth()
            .height(200.dp)
            .clip(shape)
            .background(if (localPath != null || posterBitmap != null) colors.surfaceStage else cardBg)
            .border(1.dp, colors.separator, shape)
            .clickable {
                if (localPath == null && transfer == null && !item.mediaMxcUri.isNullOrBlank()) {
                    onRequestMedia()
                }
                onOpenLightbox()
            },
    ) {
        if (posterBitmap != null) {
            Image(
                bitmap = posterBitmap!!,
                contentDescription = item.mediaFilename ?: "Video attachment",
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxWidth().height(200.dp),
            )
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(200.dp)
                    .background(Color.Black.copy(alpha = 0.25f)),
            )
        }

        if (transfer != null && localPath == null) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(16.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerVideo,
                    size = 28.dp,
                    tint = colors.accent,
                )
                Text(
                    text = item.mediaFilename ?: "Video",
                    style = type.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val frac = transfer.fraction
                if (frac != null) {
                    LinearProgressIndicator(
                        progress = { frac },
                        color = colors.accent,
                        modifier = Modifier.width(120.dp),
                    )
                } else {
                    CircularProgressIndicator(
                        color = colors.accent,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(18.dp),
                    )
                }
                Text(
                    text = ClarityStrings.signinCancel,
                    style = type.badge,
                    color = colors.danger,
                    modifier = Modifier.clickable { onCancelTransfer(transfer.transferId) },
                )
            }
        } else {
            val isDownloaded = !localPath.isNullOrBlank()
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(52.dp)
                    .clip(CircleShape)
                    .background(
                        if (isDownloaded || posterBitmap != null) {
                            Color.Black.copy(alpha = 0.62f)
                        } else {
                            colors.accent.copy(alpha = 0.16f)
                        },
                    )
                    .border(
                        1.dp,
                        if (isDownloaded || posterBitmap != null) {
                            Color.White.copy(alpha = 0.35f)
                        } else {
                            colors.accent.copy(alpha = 0.45f)
                        },
                        CircleShape,
                    ),
            ) {
                ClarityIconView(
                    icon = if (isDownloaded) ClarityIcon.MediaPlay else ClarityIcon.MediaDownload,
                    size = 22.dp,
                    tint = if (isDownloaded || posterBitmap != null) Color.White else colors.accent,
                    contentDescription = if (isDownloaded) "Play video" else "Download and play video",
                )
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(8.dp)
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(Color.Black.copy(alpha = 0.65f))
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerVideo,
                    size = 13.dp,
                    tint = Color.White,
                )
                Text(
                    text = metadataLine,
                    style = type.badge,
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

internal fun extractVideoPosterBitmap(
    path: String,
    maxDimPx: Int = VideoPosterCache.MAX_POSTER_DIM_PX,
): Bitmap? {
    VideoPosterCache.get(path)?.let { return it }
    val file = File(path)
    if (!file.exists() || file.length() <= 0L) return null
    val retriever = MediaMetadataRetriever()
    val decoded = try {
        retriever.setDataSource(path)
        val raw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            retriever.getScaledFrameAtTime(
                0L,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                maxDimPx,
                maxDimPx,
            )
        } else {
            retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
        }
        raw?.let { scalePosterBitmap(it, maxDimPx) }
    } catch (_: Exception) {
        null
    } finally {
        runCatching { retriever.release() }
    }
    if (decoded != null) {
        VideoPosterCache.put(path, decoded)
    }
    return decoded
}

@Composable
fun InlineFileCard(
    item: FfiTimelineItem,
    localPath: String?,
    transfer: MediaTransferState?,
    isInsideOwnPanel: Boolean,
    onRequestMedia: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .widthIn(max = 360.dp)
            .fillMaxWidth()
            .clip(shape)
            .background(cardBg)
            .border(1.dp, colors.separator, shape)
            .clickable {
                if (!localPath.isNullOrBlank()) {
                    scope.launch {
                        val result = MediaFileHelper.shareFile(
                            context = context,
                            localFile = File(localPath),
                            mimeType = item.mediaMimeType ?: "*/*",
                            preferredFilename = item.mediaFilename,
                        )
                        if (result == ShareFileResult.FileMissing) onRequestMedia()
                    }
                } else {
                    onRequestMedia()
                }
            }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(40.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .background(colors.surfaceSelected),
        ) {
            ClarityIconView(
                icon = ClarityIcon.ComposerFile,
                size = 20.dp,
                tint = colors.accent,
            )
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            Text(
                text = item.mediaFilename ?: "Document",
                style = type.rowTitle,
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val sizeLabel = item.mediaSizeBytes?.let { MediaFileHelper.formatFileSize(it.toLong()) }
            val sub = listOfNotNull(friendlyFileKind(item.mediaMimeType), sizeLabel).joinToString(" · ")
            Text(
                text = sub.ifBlank { "File" },
                style = type.caption,
                color = colors.textSecondary,
                maxLines = 1,
            )
            if (transfer != null) {
                val frac = transfer.fraction
                if (frac != null) {
                    LinearProgressIndicator(
                        progress = { frac },
                        color = colors.accent,
                        modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
                    )
                }
            }
        }

        ClarityIconView(
            icon = if (localPath != null) ClarityIcon.MediaShare else ClarityIcon.MediaDownload,
            size = 18.dp,
            tint = colors.accent,
            contentDescription = if (localPath != null) ClarityStrings.mediaShare else ClarityStrings.mediaSave,
        )
    }
}

@Composable
fun InlineAudioPlayerCard(
    item: FfiTimelineItem,
    localPath: String?,
    playbackState: AudioPlaybackState,
    isInsideOwnPanel: Boolean,
    onTogglePlay: () -> Unit,
    onSeek: (Float) -> Unit,
    onCycleSpeed: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val cardBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised

    val isActive = playbackState.activeItemId == item.id
    val isPlaying = isActive && playbackState.isPlaying
    val totalMs = if (isActive && playbackState.durationMs > 0L) {
        playbackState.durationMs
    } else {
        item.mediaDurationMs?.toLong()?.coerceAtLeast(1_000L) ?: 15_000L
    }
    val posMs = if (isActive) playbackState.positionMs else 0L
    val progress = (posMs.toFloat() / totalMs.toFloat()).coerceIn(0f, 1f)

    // Deterministic decorative waveform heights seeded by message ID
    val bars = remember(item.id) {
        val seed = item.id.hashCode()
        List(22) { idx ->
            val h = (((seed * 31 + idx * 17) and 0xFF) % 18) + 6
            h.dp
        }
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .widthIn(max = 340.dp)
            .fillMaxWidth()
            .clip(shape)
            .background(cardBg)
            .border(1.dp, colors.separator, shape)
            .padding(horizontal = 10.dp, vertical = 9.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(colors.accent)
                .clickable(onClick = onTogglePlay),
        ) {
            ClarityIconView(
                icon = if (isPlaying) ClarityIcon.MediaPause else ClarityIcon.MediaPlay,
                size = 18.dp,
                tint = colors.textOnAccent,
                contentDescription = if (isPlaying) "Pause" else "Play",
            )
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.weight(1f),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(24.dp),
            ) {
                bars.forEachIndexed { idx, barHeight ->
                    val frac = idx.toFloat() / bars.size.toFloat()
                    val played = frac <= progress
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .height(barHeight)
                            .clip(CircleShape)
                            .background(if (played) colors.accent else colors.textTertiary.copy(alpha = 0.35f))
                            .clickable { onSeek((idx + 0.5f) / bars.size.toFloat()) },
                    )
                }
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = "${formatDurationMs(posMs)} / ${formatDurationMs(totalMs)}",
                    style = type.badge,
                    color = colors.textSecondary,
                )
                Text(
                    text = if (item.isVoiceNote) ClarityStrings.mediaVoiceMessage else ClarityStrings.mediaAudioMessage,
                    style = type.badge,
                    color = colors.textTertiary,
                )
            }
        }

        val speedLabel = when (playbackState.speed) {
            1.5f -> "1.5×"
            2.0f -> "2×"
            else -> "1×"
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .clip(CircleShape)
                .background(colors.surfaceSelected)
                .clickable(onClick = onCycleSpeed)
                .padding(horizontal = 8.dp, vertical = 4.dp),
        ) {
            Text(
                text = speedLabel,
                style = type.badge,
                color = colors.accent,
            )
        }
    }
}

@Composable
fun UrlPreviewCard(
    preview: FfiUrlPreview,
    isInsideOwnPanel: Boolean,
    onOpenLink: ((String) -> Unit)? = null,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val shape = RoundedCornerShape(ClarityRadius.r6.dp)
    val cardBg = if (isInsideOwnPanel) colors.surfaceCanvas else colors.surfaceRaised

    Row(
        modifier = Modifier
            .widthIn(max = 460.dp)
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .clip(shape)
            .background(cardBg)
            .border(1.dp, colors.separator, shape)
            .clickable {
                val targetUrl = preview.canonicalUrl.ifBlank { preview.url }
                if (onOpenLink != null) {
                    onOpenLink(targetUrl)
                } else {
                    openSafeBrowserUrl(context, targetUrl)
                }
            },
    ) {
        Box(
            modifier = Modifier
                .width(3.dp)
                .fillMaxHeight()
                .background(colors.brandCyan),
        )
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 10.dp, vertical = 8.dp),
        ) {
            if (!preview.siteName.isNullOrBlank()) {
                Text(
                    text = preview.siteName!!,
                    style = type.badge,
                    color = colors.accent,
                    maxLines = 1,
                )
            }
            if (!preview.title.isNullOrBlank()) {
                Text(
                    text = preview.title!!,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (!preview.description.isNullOrBlank()) {
                Text(
                    text = preview.description!!,
                    style = type.secondary,
                    color = colors.textSecondary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        val thumb = preview.imageLocalPath
        if (!thumb.isNullOrBlank() && File(thumb).exists()) {
            AsyncImage(
                model = File(thumb),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .size(72.dp)
                    .padding(6.dp)
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp)),
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun EmojiPickerBottomSheet(
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var query by remember { mutableStateOf("") }

    val categories = remember {
        listOf(
            "Frequent" to listOf("👍", "❤️", "😂", "🔥", "👀", "🚀", "🎉", "👏", "🙌", "💯", "✅", "🙏"),
            "Smileys" to listOf("😀", "😊", "😄", "😁", "😅", "🤣", "🙂", "😉", "😍", "🤔", "😮", "😢", "😎", "🥳", "🤝", "🤯"),
            "Objects" to listOf("💡", "📌", "📎", "📝", "📅", "🔔", "🔒", "⚡", "✨", "🎯", "🛠️", "📦", "📊", "🌍", "☀️", "🌙"),
        )
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Text(text = ClarityStrings.a11yChooseEmoji, style = type.title, color = colors.textPrimary)
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(ClarityStrings.chatlistSearchPlaceholder) },
                singleLine = true,
                keyboardOptions = ClaritySearchKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(14.dp),
                modifier = Modifier.heightIn(max = 340.dp),
            ) {
                items(categories) { (name, emojis) ->
                    val filtered = if (query.isBlank()) emojis else emojis.filter { name.contains(query, ignoreCase = true) || it.contains(query) }
                    if (filtered.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(text = name, style = type.caption, color = colors.textSecondary)
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                filtered.forEach { emoji ->
                                    Box(
                                        contentAlignment = Alignment.Center,
                                        modifier = Modifier
                                            .size(44.dp)
                                            .clip(CircleShape)
                                            .background(colors.surfaceRaised)
                                            .clickable { onPick(emoji) },
                                    ) {
                                        Text(text = emoji, style = type.title)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReactorsBottomSheet(
    reactors: List<FfiReactionSender>,
    mediaPathCache: Map<String, String>,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val grouped = remember(reactors) { reactors.groupBy { it.emojiKey } }
    var selectedEmoji by remember { mutableStateOf<String?>(null) }
    val visible = if (selectedEmoji == null) reactors else grouped[selectedEmoji].orEmpty()

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Text(text = ClarityStrings.timelineViewReactions, style = type.title, color = colors.textPrimary)

            LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                item {
                    val isAll = selectedEmoji == null
                    Text(
                        text = "${ClarityStrings.timelineReactionsAll} (${reactors.size})",
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (isAll) colors.accent else colors.textSecondary,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (isAll) colors.surfaceSelected else colors.surfaceRaised)
                            .clickable { selectedEmoji = null }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    )
                }
                items(grouped.keys.toList()) { emoji ->
                    val isSel = selectedEmoji == emoji
                    Text(
                        text = "$emoji ${grouped[emoji]?.size ?: 0}",
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (isSel) colors.accent else colors.textSecondary,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (isSel) colors.surfaceSelected else colors.surfaceRaised)
                            .clickable { selectedEmoji = emoji }
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                    )
                }
            }

            if (visible.isEmpty()) {
                Text(
                    text = ClarityStrings.timelineReactionsEmpty,
                    style = type.bodySmall,
                    color = colors.textSecondary,
                    modifier = Modifier.padding(vertical = 12.dp),
                )
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.heightIn(max = 300.dp),
                ) {
                    items(visible, key = { "${it.eventId}-${it.actorId}" }) { sender ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            ClarityAvatar(
                                monogram = sender.avatarMonogram,
                                colorIndex = sender.avatarColorIndex,
                                size = 34.dp,
                                localImagePath = sender.avatarMxc?.let { mediaPathCache[it] },
                                presenceBorderColor = colors.surfaceOverlay,
                            )
                            Text(
                                text = sender.displayName?.takeIf { it.isNotBlank() } ?: ClarityStrings.headerUnknownPerson,
                                style = type.body,
                                color = colors.textPrimary,
                                modifier = Modifier.weight(1f),
                            )
                            Text(text = sender.emojiKey, style = type.title)
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ForwardMessageBottomSheet(
    rooms: List<FfiRoomSummary>,
    mediaPathCache: Map<String, String>,
    onSelectTargetRoom: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var query by remember { mutableStateOf("") }
    val filtered = remember(rooms, query) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) rooms else rooms.filter { it.title.lowercase().contains(q) }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.surfaceOverlay,
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s20.dp)
                .padding(bottom = ClaritySpace.s24.dp),
        ) {
            Text(text = ClarityStrings.timelineForwardMessage, style = type.title, color = colors.textPrimary)
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(ClarityStrings.chatlistSearchPlaceholder) },
                singleLine = true,
                keyboardOptions = ClaritySearchKeyboardOptions,
                modifier = Modifier.fillMaxWidth(),
            )
            LazyColumn(
                contentPadding = PaddingValues(vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.heightIn(max = 320.dp),
            ) {
                items(filtered, key = { it.id }) { room ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .clickable { onSelectTargetRoom(room.id) }
                            .padding(horizontal = 8.dp, vertical = 10.dp),
                    ) {
                        ClarityAvatar(
                            monogram = room.avatarMonogram,
                            colorIndex = room.avatarColorIndex,
                            size = 38.dp,
                            localImagePath = room.avatarMxc?.let { mediaPathCache[it] },
                            presenceBorderColor = colors.surfaceOverlay,
                        )
                        Text(
                            text = room.title,
                            style = type.rowTitle,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

fun openSafeBrowserUrl(context: android.content.Context, rawUrl: String) {
    val trimmed = rawUrl.trim()
    if (!trimmed.startsWith("https://", ignoreCase = true) &&
        !trimmed.startsWith("http://", ignoreCase = true)
    ) {
        return
    }
    val uri = Uri.parse(trimmed)
    runCatching {
        CustomTabsIntent.Builder().build().launchUrl(context, uri)
    }.onFailure {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
    }
}

private fun friendlyFileKind(mimeType: String?): String {
    val raw = (mimeType ?: "").lowercase().substringBefore(';').trim()
    return when {
        raw == "application/pdf" -> "PDF"
        raw.startsWith("image/") -> "Image"
        raw.startsWith("video/") -> "Video"
        raw.startsWith("audio/") -> "Audio"
        raw.contains("zip") || raw.contains("tar") || raw.contains("gzip") -> "Archive"
        raw.contains("word") || raw.contains("document") -> "Document"
        raw.contains("sheet") || raw.contains("excel") || raw == "text/csv" -> "Spreadsheet"
        raw.isBlank() -> "File"
        else -> "File"
    }
}

fun formatDurationMs(ms: Long): String {
    val totalSec = (ms / 1000L).coerceAtLeast(0L)
    val mins = totalSec / 60L
    val secs = totalSec % 60L
    return "%d:%02d".format(mins, secs)
}

internal fun decodeSampledBitmap(path: String, maxDimPx: Int): android.graphics.Bitmap? {
    return runCatching {
        val file = File(path)
        if (!file.exists()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        val maxSide = maxOf(bounds.outWidth, bounds.outHeight)
        if (maxSide <= 0) return null
        var sampleSize = 1
        while (maxSide / sampleSize > maxDimPx) {
            sampleSize *= 2
        }
        BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sampleSize })
    }.getOrNull()
}
