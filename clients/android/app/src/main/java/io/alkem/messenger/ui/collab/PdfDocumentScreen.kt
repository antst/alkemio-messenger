package io.alkem.messenger.ui.collab

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import io.alkem.messenger.core.ActiveDiscussionState
import io.alkem.messenger.core.ActivePdfDocumentState
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.ui.spaces.DiscussionPanel
import io.alkem.messenger.ui.spaces.PhoneDiscussionBottomSheet
import io.alkem.messenger.ui.spaces.ReturnStrip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.FfiTimelineItem
import java.io.Closeable
import java.io.File

/**
 * Thread-safe closeable handle wrapping Android [PdfRenderer] + [ParcelFileDescriptor].
 * Always closes each [PdfRenderer.Page], the [PdfRenderer], and the underlying descriptor.
 */
internal class NativePdfRendererHandle private constructor(
    private val descriptor: ParcelFileDescriptor,
    private val renderer: PdfRenderer,
) : Closeable {
    val pageCount: Int = renderer.pageCount

    @Synchronized
    fun renderPage(index: Int, maxWidthPx: Int = 1600): Bitmap? {
        if (index !in 0 until pageCount) return null
        val page = renderer.openPage(index)
        return try {
            val scale = (maxWidthPx.toFloat() / page.width.coerceAtLeast(1)).coerceIn(1f, 3f)
            val width = (page.width * scale).toInt().coerceIn(1, 2400)
            val height = (page.height * scale).toInt().coerceIn(1, 3400)
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(AndroidColor.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            bitmap
        } finally {
            page.close()
        }
    }

    @Synchronized
    override fun close() {
        runCatching { renderer.close() }
        runCatching { descriptor.close() }
    }

    companion object {
        fun open(localPath: String): NativePdfRendererHandle? = runCatching {
            val file = File(localPath)
            if (!file.isFile || file.length() <= 0L) return null
            val pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = try {
                PdfRenderer(pfd)
            } catch (t: Throwable) {
                runCatching { pfd.close() }
                throw t
            }
            NativePdfRendererHandle(pfd, renderer)
        }.getOrNull()
    }
}

/**
 * Full-screen Native In-App PDF Viewer (`WP-M7-1c`, zero web-client fallback).
 *
 * - Renders pages natively via [android.graphics.pdf.PdfRenderer] on [Dispatchers.IO].
 * - Supports pinch-zoom & zoom controls, Previous/Next page navigation (`Page X of Y`),
 *   Share (`FileProvider`), Save As (SAF `CreateDocument`), canonical `"Open in browser"`
 *   (hidden when absent), and toggleable attached Discussion (`setRoomInterestSlot("pdf:$docId", ...)`).
 */
@Composable
fun PdfDocumentScreen(
    pdf: ActivePdfDocumentState,
    activeDiscussion: ActiveDiscussionState?,
    mediaPathCache: Map<String, String>,
    isCompact: Boolean,
    isDemoMode: Boolean,
    onClose: () -> Unit,
    onReload: () -> Unit,
    onToggleDiscussion: () -> Unit,
    onOpenLink: (String) -> Unit,
    onDiscussionComposerChanged: (String) -> Unit,
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var currentPageIndex by remember(pdf.documentId, pdf.reloadNonce) { mutableIntStateOf(0) }
    var totalPages by remember(pdf.documentId, pdf.reloadNonce) { mutableIntStateOf(if (isDemoMode) 3 else 0) }
    var renderedBitmap by remember(pdf.documentId, pdf.reloadNonce) { mutableStateOf<Bitmap?>(null) }
    var renderError by remember(pdf.documentId, pdf.reloadNonce) { mutableStateOf<String?>(null) }
    var zoomScale by remember(pdf.documentId, pdf.reloadNonce) { mutableFloatStateOf(1f) }
    var panOffset by remember(pdf.documentId, pdf.reloadNonce) { mutableStateOf(Offset.Zero) }
    var rendererHandle by remember(pdf.documentId, pdf.reloadNonce) { mutableStateOf<NativePdfRendererHandle?>(null) }

    val safeBrowserUrl = pdf.safeOpenInBrowserUrl
    val localPath = pdf.cached?.localPath

    // Save As (SAF CreateDocument)
    val savePdfLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/pdf"),
    ) { destUri: Uri? ->
        val srcPath = pdf.cached?.localPath ?: return@rememberLauncherForActivityResult
        if (destUri != null) {
            scope.launch(Dispatchers.IO) {
                runCatching {
                    File(srcPath).inputStream().use { input ->
                        context.contentResolver.openOutputStream(destUri)?.use { output ->
                            input.copyTo(output)
                        }
                    }
                }
            }
        }
    }

    // Open & close NativePdfRendererHandle cleanly on IO dispatcher
    LaunchedEffect(localPath, isDemoMode) {
        if (isDemoMode || localPath.isNullOrBlank()) return@LaunchedEffect
        val opened = withContext(Dispatchers.IO) { NativePdfRendererHandle.open(localPath) }
        if (opened == null || opened.pageCount <= 0) {
            opened?.close()
            renderError = ClarityStrings.pdfLoadFailed
            return@LaunchedEffect
        }
        rendererHandle?.close()
        rendererHandle = opened
        totalPages = opened.pageCount
        currentPageIndex = 0
        renderError = null
    }

    // Render active page on IO dispatcher whenever handle or page index changes
    LaunchedEffect(rendererHandle, currentPageIndex) {
        val handle = rendererHandle ?: return@LaunchedEffect
        val bmp = withContext(Dispatchers.IO) { handle.renderPage(currentPageIndex) }
        if (bmp != null) {
            renderedBitmap = bmp
            renderError = null
        } else {
            renderError = ClarityStrings.pdfLoadFailed
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            rendererHandle?.close()
            rendererHandle = null
        }
    }

    fun openExternalUrl(url: String) {
        val parsed = runCatching { Uri.parse(url) }.getOrNull() ?: return
        if (parsed.scheme?.lowercase() != "https" && parsed.scheme?.lowercase() != "http") return
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, parsed).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    fun shareCachedPdf(ctx: Context, path: String, filename: String) {
        scope.launch(Dispatchers.IO) {
            val uri = runCatching {
                val src = File(path)
                if (!src.isFile) return@runCatching null
                val exportDir = File(ctx.cacheDir, "shared_exports").apply { mkdirs() }
                val safeName = filename.ifBlank { "document.pdf" }
                    .replace(Regex("[^A-Za-z0-9._-]"), "_")
                val staged = File(exportDir, safeName)
                src.copyTo(staged, overwrite = true)
                val authority = "${ctx.packageName}.fileprovider"
                FileProvider.getUriForFile(ctx, authority, staged)
            }.getOrNull() ?: return@launch
            withContext(Dispatchers.Main) {
                runCatching {
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        this.type = "application/pdf"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        putExtra(Intent.EXTRA_TITLE, filename)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    ctx.startActivity(Intent.createChooser(intent, ClarityStrings.pdfShare))
                }
            }
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        if (!pdf.returnTitle.isNullOrBlank()) {
            ReturnStrip(title = pdf.returnTitle, onClick = onClose)
        }

        // Top Bar (all interactive controls >= 48 dp touch targets)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 6.dp, vertical = 4.dp),
        ) {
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
                    size = 18.dp,
                    tint = colors.textPrimary,
                )
            }

            ClarityIconView(
                icon = ClarityIcon.ComposerFile,
                size = 18.dp,
                tint = colors.accent,
            )
            Spacer(Modifier.width(4.dp))

            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = pdf.title,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = if (totalPages > 0) {
                    ClarityStrings.pdfPageOf
                        .replace("{current}", (currentPageIndex + 1).toString())
                        .replace("{total}", totalPages.toString())
                } else {
                    ClarityStrings.pdfKindLabel
                }
                Text(
                    text = subtitle,
                    style = type.badge,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (localPath != null && !isDemoMode) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable {
                            shareCachedPdf(context, localPath, pdf.cached.filename)
                        }
                        .semantics { contentDescription = ClarityStrings.pdfShare },
                ) {
                    ClarityIconView(icon = ClarityIcon.DocShare, size = 17.dp, tint = colors.textSecondary)
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable {
                            savePdfLauncher.launch(pdf.cached.filename.ifBlank { "${pdf.title}.pdf" })
                        }
                        .semantics { contentDescription = ClarityStrings.pdfDownload },
                ) {
                    ClarityIconView(icon = ClarityIcon.DocExport, size = 17.dp, tint = colors.textSecondary)
                }
            }

            if (safeBrowserUrl != null) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable { openExternalUrl(safeBrowserUrl) }
                        .semantics { contentDescription = ClarityStrings.officeOpenInBrowser },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.MessageExternalLink,
                        size = 17.dp,
                        tint = colors.textSecondary,
                    )
                }
            }

            if (!pdf.discussionRoomId.isNullOrBlank()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onToggleDiscussion)
                        .semantics { contentDescription = ClarityStrings.spacesDiscussion },
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (pdf.showDiscussion) colors.surfaceSelected else colors.surfaceRaised)
                            .border(
                                1.dp,
                                if (pdf.showDiscussion) colors.accent else colors.separator,
                                CircleShape,
                            )
                            .padding(horizontal = 10.dp, vertical = 7.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.SpacesDiscussion,
                            size = 15.dp,
                            tint = if (pdf.showDiscussion) colors.accent else colors.textPrimary,
                        )
                        if (!isCompact) {
                            Text(
                                text = ClarityStrings.spacesDiscussion,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = if (pdf.showDiscussion) colors.accent else colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
            Column(modifier = Modifier.weight(1f).fillMaxHeight()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .background(colors.surfaceSidebar)
                        .pointerInput(Unit) {
                            detectTransformGestures { _, pan, zoom, _ ->
                                val nextScale = (zoomScale * zoom).coerceIn(1f, 3f)
                                zoomScale = nextScale
                                panOffset = if (nextScale > 1.01f) panOffset + pan else Offset.Zero
                            }
                        },
                ) {
                    val effectiveError = pdf.errorMessage ?: renderError
                    when {
                        pdf.isLoading && pdf.cached == null -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(26.dp),
                                    strokeWidth = 2.dp,
                                    color = colors.accent,
                                )
                                Text(
                                    text = ClarityStrings.pdfLoading,
                                    style = type.secondary,
                                    color = colors.textSecondary,
                                )
                            }
                        }
                        !effectiveError.isNullOrBlank() -> {
                            Column(
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier.padding(ClaritySpace.s24.dp),
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.StatusAlert,
                                    size = 28.dp,
                                    tint = colors.warning,
                                )
                                Text(
                                    text = ClarityStrings.pdfLoadFailed,
                                    style = type.rowTitle,
                                    color = colors.textPrimary,
                                )
                                Text(
                                    text = effectiveError,
                                    style = type.caption,
                                    color = colors.textSecondary,
                                    textAlign = TextAlign.Center,
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Button(
                                        onClick = {
                                            renderError = null
                                            onReload()
                                        },
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = colors.accent,
                                            contentColor = colors.textOnAccent,
                                        ),
                                        modifier = Modifier.heightIn(min = 48.dp),
                                    ) {
                                        Text(ClarityStrings.officeReload)
                                    }
                                    if (safeBrowserUrl != null) {
                                        OutlinedButton(
                                            onClick = { openExternalUrl(safeBrowserUrl) },
                                            modifier = Modifier.heightIn(min = 48.dp),
                                        ) {
                                            Text(ClarityStrings.officeOpenInBrowser, color = colors.accent)
                                        }
                                    }
                                }
                            }
                        }
                        isDemoMode -> {
                            DemoPdfPageCanvas(
                                title = pdf.title,
                                pageNumber = currentPageIndex + 1,
                                totalPages = totalPages.coerceAtLeast(1),
                                zoomScale = zoomScale,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                        renderedBitmap != null -> {
                            Image(
                                bitmap = renderedBitmap!!.asImageBitmap(),
                                contentDescription = pdf.title,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier
                                    .fillMaxSize()
                                    .padding(ClaritySpace.s12.dp)
                                    .graphicsLayer(
                                        scaleX = zoomScale,
                                        scaleY = zoomScale,
                                        translationX = panOffset.x,
                                        translationY = panOffset.y,
                                    ),
                            )
                        }
                    }
                }

                // Bottom Page & Zoom Navigation Bar (48 dp targets)
                if (totalPages > 0 && pdf.errorMessage == null && renderError == null) {
                    HorizontalDivider(color = colors.separator)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(colors.surfaceCanvas)
                            .padding(horizontal = ClaritySpace.s12.dp, vertical = 4.dp),
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable(enabled = currentPageIndex > 0) {
                                    currentPageIndex = (currentPageIndex - 1).coerceAtLeast(0)
                                    zoomScale = 1f
                                    panOffset = Offset.Zero
                                }
                                .semantics { contentDescription = "Previous page" },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.ActionChevronLeft,
                                size = 18.dp,
                                tint = if (currentPageIndex > 0) colors.textPrimary else colors.textTertiary,
                            )
                        }

                        Text(
                            text = ClarityStrings.pdfPageOf
                                .replace("{current}", (currentPageIndex + 1).toString())
                                .replace("{total}", totalPages.toString()),
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textPrimary,
                        )

                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable(enabled = currentPageIndex < totalPages - 1) {
                                    currentPageIndex = (currentPageIndex + 1).coerceAtMost(totalPages - 1)
                                    zoomScale = 1f
                                    panOffset = Offset.Zero
                                }
                                .semantics { contentDescription = "Next page" },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.ActionChevronRight,
                                size = 18.dp,
                                tint = if (currentPageIndex < totalPages - 1) colors.textPrimary else colors.textTertiary,
                            )
                        }

                        Spacer(Modifier.weight(1f))

                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable(enabled = zoomScale > 1f) {
                                    zoomScale = (zoomScale - 0.5f).coerceAtLeast(1f)
                                    if (zoomScale <= 1.01f) panOffset = Offset.Zero
                                }
                                .semantics { contentDescription = "Zoom out" },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.MediaZoomOut,
                                size = 17.dp,
                                tint = if (zoomScale > 1f) colors.textPrimary else colors.textTertiary,
                            )
                        }

                        Text(
                            text = "${(zoomScale * 100).toInt()}%",
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textSecondary,
                        )

                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable(enabled = zoomScale < 3f) {
                                    zoomScale = (zoomScale + 0.5f).coerceAtMost(3f)
                                }
                                .semantics { contentDescription = "Zoom in" },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.MediaZoomIn,
                                size = 17.dp,
                                tint = if (zoomScale < 3f) colors.textPrimary else colors.textTertiary,
                            )
                        }
                    }
                }
            }

            // Tablet docked right-hand Discussion column
            if (!isCompact && pdf.showDiscussion && activeDiscussion != null) {
                VerticalDivider(color = colors.separator)
                DiscussionPanel(
                    discussion = activeDiscussion,
                    mediaPathCache = mediaPathCache,
                    showHeader = true,
                    showCloseButton = true,
                    onClose = onToggleDiscussion,
                    onOpenLink = onOpenLink,
                    onComposerTextChanged = onDiscussionComposerChanged,
                    onSend = onSendDiscussionMessage,
                    onToggleReaction = onToggleDiscussionReaction,
                    modifier = Modifier
                        .width(340.dp)
                        .fillMaxHeight(),
                )
            }
        }
    }

    // Phone 3-step height Discussion bottom sheet over Native PDF Viewer
    if (isCompact && pdf.showDiscussion && activeDiscussion != null) {
        PhoneDiscussionBottomSheet(
            discussion = activeDiscussion,
            mediaPathCache = mediaPathCache,
            onDismiss = onToggleDiscussion,
            onOpenLink = onOpenLink,
            onComposerTextChanged = onDiscussionComposerChanged,
            onSend = onSendDiscussionMessage,
            onToggleReaction = onToggleDiscussionReaction,
        )
    }
}

@Composable
private fun DemoPdfPageCanvas(
    title: String,
    pageNumber: Int,
    totalPages: Int,
    zoomScale: Float,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.padding(ClaritySpace.s16.dp),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer(scaleX = zoomScale, scaleY = zoomScale)
                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                .background(colors.surfaceCanvas)
                .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
                .padding(ClaritySpace.s24.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = ClarityStrings.pdfKindLabel,
                    style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accent,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceSelected)
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                )
                Spacer(Modifier.weight(1f))
                Text(
                    text = ClarityStrings.pdfPageOf
                        .replace("{current}", pageNumber.toString())
                        .replace("{total}", totalPages.toString()),
                    style = type.badge,
                    color = colors.textSecondary,
                )
            }
            Text(
                text = title,
                style = type.title,
                color = colors.textPrimary,
            )
            HorizontalDivider(color = colors.separator)
            Text(
                text = "Executive Summary — Municipal Decarbonisation Milestones",
                style = type.rowTitle,
                color = colors.textPrimary,
            )
            Text(
                text = "Partner cities commit to transparent quarterly energy telemetry, shared electric depot procurement standards, and open community impact reporting across all participating corridors.",
                style = type.body,
                color = colors.textSecondary,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = "• 34% peak-load reduction across articulated transit routes\n• Open data schema published under EUPL-1.2\n• Joint municipal co-financing review scheduled for Q2",
                style = type.bodySmall,
                color = colors.textPrimary,
            )
        }
    }
}
