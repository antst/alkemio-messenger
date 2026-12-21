package io.alkem.messenger.ui.collab

import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.net.Uri
import android.text.Editable
import android.text.Layout
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.TextWatcher
import android.text.style.AbsoluteSizeSpan
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.text.style.UnderlineSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import androidx.activity.compose.BackHandler
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import io.alkem.messenger.core.ActiveMemoState
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.CollabBanner
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.MemoFlow
import uniffi.alkemio_ffi.MemoMarkKind
import uniffi.alkemio_ffi.MemoNodeKind
import uniffi.alkemio_ffi.MemoSegment
import java.io.File

/**
 * Native Android Collaborative Memo Editor (`WP-COLLAB-1b`):
 * - Tablet (`isTablet = true`): 52 dp Clarity header + floating formatting palette + `memo`-scoped Ctrl chords.
 * - Phone (`isTablet = false`): Compact header (3 avatars, icon-only status) + 44 dp keyboard accessory bar + `Aa` format sheet.
 * - Native `EditText` (`SpannableStringBuilder`) Flow Mirror per flow segment + Compose table segments + all 11 banners.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MemoEditorScreen(
    memo: ActiveMemoState,
    store: AlkemioStore,
    isTablet: Boolean,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current

    var showOverflowMenu by remember { mutableStateOf(false) }
    var showFormatSheet by remember { mutableStateOf(false) }
    var showLinkDialog by remember { mutableStateOf(false) }
    var linkInput by remember { mutableStateOf("") }
    var showFindBar by remember { mutableStateOf(false) }
    var showUnsavedDialog by remember { mutableStateOf(false) }
    var renamingTitle by remember { mutableStateOf(false) }
    var renameInput by remember(memo.title) { mutableStateOf(memo.title) }
    var selStart by remember { mutableIntStateOf(0) }
    var selEnd by remember { mutableIntStateOf(0) }

    fun handleBackOrClose() {
        if (memo.closingBlocked) {
            showUnsavedDialog = true
        } else {
            onClose()
        }
    }

    BackHandler(onBack = ::handleBackOrClose)

    fun shareFile(filename: String, mimeType: String, bytes: ByteArray) {
        runCatching {
            val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
            val outFile = File(exportDir, filename)
            outFile.writeBytes(bytes)
            val uri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                outFile,
            )
            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                this.type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(shareIntent, filename))
        }
    }

    fun exportMarkdown() {
        val md = store.memoExportMarkdown(memo.documentId)
        val safeName = memo.title.replace(Regex("[^a-zA-Z0-9._-]+"), "-") + ".md"
        shareFile(safeName, "text/markdown", md.toByteArray(Charsets.UTF_8))
    }

    fun exportPdf() {
        store.memoExportPdf(memo.documentId) { res ->
            res.onSuccess { bytes ->
                val safeName = memo.title.replace(Regex("[^a-zA-Z0-9._-]+"), "-") + ".pdf"
                shareFile(safeName, "application/pdf", bytes)
            }
        }
    }

    fun openBrowserUrl(rawUrl: String?) {
        val url = rawUrl?.trim() ?: return
        if (!url.startsWith("https://", true) && !url.startsWith("http://", true)) return
        runCatching {
            CustomTabsIntent.Builder().build().launchUrl(context, Uri.parse(url))
        }.onFailure {
            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url))) }
        }
    }

    // `memo`-scoped hardware keyboard shortcuts (`Ctrl+K`, `Ctrl+E`, `Ctrl+F`, `Ctrl+B/I/U`, `Ctrl+Z/Y`)
    // scoped strictly inside the Memo editor so they never clash with `app`-scoped Quick Switcher (`Ctrl+K`).
    val keyModifier = Modifier.onPreviewKeyEvent { ev ->
        if (ev.type != KeyEventType.KeyDown || !ev.isCtrlPressed) return@onPreviewKeyEvent false
        when {
            ev.key == Key.B && ev.isShiftPressed -> {
                store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.BLOCKQUOTE)
                true
            }
            ev.key == Key.B -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.BOLD)
                true
            }
            ev.key == Key.I -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.ITALIC)
                true
            }
            ev.key == Key.U -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.UNDERLINE)
                true
            }
            ev.key == Key.S && ev.isShiftPressed -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.STRIKE)
                true
            }
            ev.key == Key.E && ev.isShiftPressed -> {
                exportPdf()
                true
            }
            ev.key == Key.E -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.CODE)
                true
            }
            ev.key == Key.H && ev.isShiftPressed -> {
                store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.HIGHLIGHT)
                true
            }
            ev.key == Key.K -> {
                if (memo.status.editable) showLinkDialog = true
                true
            }
            ev.key == Key.F -> {
                showFindBar = !showFindBar
                true
            }
            ev.key == Key.Z && ev.isShiftPressed -> {
                store.memoRedo(memo.documentId)
                true
            }
            ev.key == Key.Z -> {
                store.memoUndo(memo.documentId)
                true
            }
            ev.key == Key.Y -> {
                store.memoRedo(memo.documentId)
                true
            }
            else -> false
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas)
            .imePadding()
            .then(keyModifier),
    ) {
        // ---- Clarity Header (52 dp tablet / compact mobile) ----
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .height(ClarityLayout.headerHeight.dp)
                .padding(horizontal = 12.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .clickable(onClick = ::handleBackOrClose),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionChevronLeft,
                    size = 18.dp,
                    tint = colors.textPrimary,
                    contentDescription = ClarityStrings.inspectorClose,
                )
            }

            if (isTablet) {
                ClarityIconView(
                    icon = ClarityIcon.DocMemo,
                    size = 16.dp,
                    tint = colors.accent,
                )
            }

            Column(modifier = Modifier.weight(1f)) {
                if (renamingTitle && memo.canRename) {
                    BasicTextField(
                        value = renameInput,
                        onValueChange = { renameInput = it },
                        singleLine = true,
                        textStyle = type.title.copy(color = colors.textPrimary),
                        cursorBrush = SolidColor(colors.accent),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r4.dp))
                            .background(colors.surfaceRaised)
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                } else {
                    Text(
                        text = memo.title,
                        style = type.title,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = if (memo.canRename) {
                            Modifier.clickable {
                                renameInput = memo.title
                                renamingTitle = true
                            }
                        } else {
                            Modifier
                        },
                    )
                }
                if (isTablet) {
                    Text(
                        text = memo.contextLine,
                        style = type.secondary,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            if (renamingTitle) {
                TextButton(
                    onClick = {
                        store.memoRename(memo.documentId, renameInput)
                        renamingTitle = false
                    },
                ) {
                    Text(ClarityStrings.mediaSave, color = colors.accent)
                }
            }

            // Presence Stack (3 max on phone, 5 max on tablet)
            val maxAvatars = if (isTablet) 5 else 3
            val collaborators = memo.snapshot.collaborators
            if (collaborators.isNotEmpty()) {
                Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) {
                    collaborators.take(maxAvatars).forEach { col ->
                        val colColor = parseHexColorOrDefault(col.color, colors.accent)
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .background(colColor)
                                .border(2.dp, colors.surfaceCanvas, CircleShape),
                        ) {
                            Text(
                                text = collaboratorInitials(col.name),
                                style = type.badge,
                                color = Color.White,
                            )
                        }
                    }
                    if (collaborators.size > maxAvatars) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(2.dp, colors.surfaceCanvas, CircleShape),
                        ) {
                            Text(
                                text = "+${collaborators.size - maxAvatars}",
                                style = type.badge,
                                color = colors.textSecondary,
                            )
                        }
                    }
                }
            }

            // Status Pill (icon + label on tablet, icon-only on phone)
            MemoStatusPill(memo = memo, showLabel = isTablet)

            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .clickable { showOverflowMenu = true },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionMore,
                        size = 18.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.timelineMoreActions,
                    )
                }
                DropdownMenu(
                    expanded = showOverflowMenu,
                    onDismissRequest = { showOverflowMenu = false },
                ) {
                    if (memo.canRename) {
                        DropdownMenuItem(
                            text = { Text(ClarityStrings.docRename) },
                            onClick = {
                                showOverflowMenu = false
                                renameInput = memo.title
                                renamingTitle = true
                            },
                        )
                    }
                    if (!memo.browserUrl.isNullOrBlank()) {
                        DropdownMenuItem(
                            text = { Text(ClarityStrings.docCopyLink) },
                            onClick = {
                                showOverflowMenu = false
                                clipboard.setText(AnnotatedString(memo.browserUrl))
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(ClarityStrings.docOpenInBrowser) },
                            onClick = {
                                showOverflowMenu = false
                                openBrowserUrl(memo.browserUrl)
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.docExportPdf) },
                        onClick = {
                            showOverflowMenu = false
                            exportPdf()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.docExportMarkdown) },
                        onClick = {
                            showOverflowMenu = false
                            exportMarkdown()
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.memoFind) },
                        onClick = {
                            showOverflowMenu = false
                            showFindBar = !showFindBar
                        },
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        // ---- Single Inline Recovery Banner (all 11 rows of spec §1.6) ----
        val banner = memo.status.banner
        if (banner != null) {
            MemoRecoveryBanner(
                banner = banner,
                onExport = ::exportMarkdown,
                onReload = { store.memoReloadSaved(memo.documentId) },
                onRetry = { store.memoRetry(memo.documentId) },
                onOpenBrowser = { openBrowserUrl(memo.browserUrl) },
                onClose = onClose,
            )
            HorizontalDivider(color = colors.separator)
        }

        // ---- Optional Inline Find Bar ----
        if (showFindBar) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceRaised)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            ) {
                BasicTextField(
                    value = memo.findQuery,
                    onValueChange = { store.memoSetFindQuery(memo.documentId, it) },
                    singleLine = true,
                    textStyle = type.bodySmall.copy(color = colors.textPrimary),
                    cursorBrush = SolidColor(colors.accent),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        if (memo.findQuery.isEmpty()) {
                            Text(ClarityStrings.memoFind, style = type.bodySmall, color = colors.textTertiary)
                        }
                        inner()
                    },
                )
                if (memo.findQuery.isNotEmpty()) {
                    Text(
                        text = if (memo.findMatchOffsets.isEmpty()) {
                            "0/0"
                        } else {
                            "${memo.findCurrentIndex + 1}/${memo.findMatchOffsets.size}"
                        },
                        style = type.caption,
                        color = colors.textSecondary,
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .clickable { store.memoFindPrev(memo.documentId) },
                ) {
                    ClarityIconView(ClarityIcon.ActionChevronUp, size = 15.dp, tint = colors.textSecondary)
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .clickable { store.memoFindNext(memo.documentId) },
                ) {
                    ClarityIconView(ClarityIcon.ActionChevronDown, size = 15.dp, tint = colors.textSecondary)
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .clickable { showFindBar = false },
                ) {
                    ClarityIconView(ClarityIcon.ActionClose, size = 15.dp, tint = colors.textSecondary)
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        // ---- Main Canvas + Tablet Floating Formatting Palette ----
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(
                        top = if (isTablet && memo.status.editable) 64.dp else 16.dp,
                        bottom = 40.dp,
                        start = if (isTablet) 32.dp else 16.dp,
                        end = if (isTablet) 32.dp else 16.dp,
                    ),
            ) {
                Column(
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                    modifier = Modifier
                        .widthIn(max = ClarityLayout.textMeasure.dp)
                        .fillMaxWidth(),
                ) {
                    // Remote Collaborator Live Caret Chips
                    val activePeers = memo.snapshot.collaborators.filter { it.selection != null }
                    if (activePeers.isNotEmpty()) {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.horizontalScroll(rememberScrollState()),
                        ) {
                            activePeers.forEach { peer ->
                                val col = parseHexColorOrDefault(peer.color, colors.accent)
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(ClarityRadius.r4.dp))
                                        .background(col.copy(alpha = 0.14f))
                                        .border(1.dp, col.copy(alpha = 0.45f), RoundedCornerShape(ClarityRadius.r4.dp))
                                        .padding(horizontal = 8.dp, vertical = 3.dp),
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(width = 2.dp, height = 12.dp)
                                            .background(col),
                                    )
                                    Text(
                                        text = peer.name,
                                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                        color = col,
                                    )
                                }
                            }
                        }
                    }

                    // Render each Flow or Table segment
                    memo.snapshot.segments.forEachIndexed { segIdx, seg ->
                        when (seg) {
                            is MemoSegment.Flow -> {
                                NativeFlowMirrorEditText(
                                    flow = seg.flow,
                                    revision = memo.snapshot.revision,
                                    editable = memo.status.editable,
                                    palette = colors,
                                    onSelectionChanged = { s, e ->
                                        selStart = s
                                        selEnd = e
                                    },
                                    onReplace = { start, end, inserted ->
                                        store.memoReplace(memo.documentId, segIdx, null, start, end, inserted)
                                    },
                                )
                            }
                            is MemoSegment.Table -> {
                                MemoTableSegmentView(
                                    table = seg,
                                    editable = memo.status.editable,
                                    onCellChanged = { cellIdx, origLen, next ->
                                        store.memoReplace(memo.documentId, segIdx, cellIdx, 0, origLen, next)
                                    },
                                )
                            }
                        }
                    }
                }
            }

            // Tablet Floating Formatting Palette (Clarity single-bar rule, 8 dp below header)
            if (isTablet && memo.status.editable) {
                Surface(
                    shape = RoundedCornerShape(ClarityRadius.r14.dp),
                    color = colors.surfaceOverlay,
                    shadowElevation = 4.dp,
                    modifier = Modifier
                        .align(Alignment.TopCenter)
                        .padding(top = 8.dp, start = 16.dp, end = 16.dp)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp)),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        modifier = Modifier
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                    ) {
                        PaletteActionButton(ClarityIcon.MemoHeading, ClarityStrings.memoHeading) { showFormatSheet = true }
                        PaletteActionButton(ClarityIcon.MemoBold, ClarityStrings.memoBold) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.BOLD)
                        }
                        PaletteActionButton(ClarityIcon.MemoItalic, ClarityStrings.memoItalic) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.ITALIC)
                        }
                        PaletteActionButton(ClarityIcon.MemoUnderline, ClarityStrings.memoUnderline) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.UNDERLINE)
                        }
                        PaletteActionButton(ClarityIcon.MemoStrikethrough, ClarityStrings.memoStrikethrough) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.STRIKE)
                        }
                        PaletteActionButton(ClarityIcon.MemoCode, ClarityStrings.memoInlineCode) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.CODE)
                        }
                        PaletteActionButton(ClarityIcon.MemoHighlight, ClarityStrings.memoHighlight) {
                            store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.HIGHLIGHT)
                        }
                        PaletteActionButton(ClarityIcon.MemoBulletList, ClarityStrings.memoBulletList) {
                            store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.BULLET_LIST)
                        }
                        PaletteActionButton(ClarityIcon.MemoNumberedList, ClarityStrings.memoNumberedList) {
                            store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.ORDERED_LIST)
                        }
                        PaletteActionButton(ClarityIcon.MemoQuote, ClarityStrings.memoQuote) {
                            store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.BLOCKQUOTE)
                        }
                        PaletteActionButton(ClarityIcon.MemoCodeBlock, ClarityStrings.memoCodeBlock) {
                            store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.CODE_BLOCK)
                        }
                        PaletteActionButton(ClarityIcon.MessageLink, ClarityStrings.memoLink) { showLinkDialog = true }
                        PaletteActionButton(ClarityIcon.MemoTable, ClarityStrings.memoTable) {
                            store.memoInsertTable(memo.documentId, 3, 3)
                        }
                        PaletteActionButton(
                            ClarityIcon.MemoUndo,
                            ClarityStrings.docUndo,
                            enabled = memo.snapshot.canUndo,
                        ) { store.memoUndo(memo.documentId) }
                        PaletteActionButton(
                            ClarityIcon.MemoRedo,
                            ClarityStrings.docRedo,
                            enabled = memo.snapshot.canRedo,
                        ) { store.memoRedo(memo.documentId) }
                    }
                }
            }
        }

        // ---- Phone 44 dp Keyboard Accessory Bar (spec §2.8) ----
        if (!isTablet && memo.status.editable) {
            HorizontalDivider(color = colors.separator)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp)
                    .background(colors.surfaceSidebar)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 8.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .clickable { showFormatSheet = true },
                ) {
                    Text("Aa", style = type.rowTitle, color = colors.accent)
                }
                PhoneAccessoryButton(ClarityIcon.MemoBold, ClarityStrings.memoBold) {
                    store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.BOLD)
                }
                PhoneAccessoryButton(ClarityIcon.MemoItalic, ClarityStrings.memoItalic) {
                    store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.ITALIC)
                }
                PhoneAccessoryButton(ClarityIcon.MemoBulletList, ClarityStrings.memoBulletList) {
                    store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.BULLET_LIST)
                }
                PhoneAccessoryButton(ClarityIcon.MemoNumberedList, ClarityStrings.memoNumberedList) {
                    store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.ORDERED_LIST)
                }
                PhoneAccessoryButton(ClarityIcon.MessageLink, ClarityStrings.memoLink) { showLinkDialog = true }
                PhoneAccessoryButton(ClarityIcon.MemoTable, ClarityStrings.memoTable) {
                    store.memoInsertTable(memo.documentId, 3, 3)
                }
                PhoneAccessoryButton(ClarityIcon.MemoUndo, ClarityStrings.docUndo, enabled = memo.snapshot.canUndo) {
                    store.memoUndo(memo.documentId)
                }
                PhoneAccessoryButton(ClarityIcon.MemoRedo, ClarityStrings.docRedo, enabled = memo.snapshot.canRedo) {
                    store.memoRedo(memo.documentId)
                }
            }
        }
    }

    // `Aa` Format Bottom Sheet (Apple Notes / Clarity mobile pattern)
    if (showFormatSheet) {
        ModalBottomSheet(
            onDismissRequest = { showFormatSheet = false },
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            ) {
                Text(ClarityStrings.memoHeading, style = type.title, color = colors.textPrimary)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                ) {
                    FormatChip(ClarityStrings.memoStyleText) {
                        store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.PARAGRAPH)
                        showFormatSheet = false
                    }
                    (1..3).forEach { lvl ->
                        FormatChip("H$lvl") {
                            store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.HEADING, lvl.toUInt())
                            showFormatSheet = false
                        }
                    }
                    FormatChip(ClarityStrings.memoQuote) {
                        store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.BLOCKQUOTE)
                        showFormatSheet = false
                    }
                    FormatChip(ClarityStrings.memoCodeBlock) {
                        store.memoApplyBlockStyle(memo.documentId, 0, selEnd, MemoNodeKind.CODE_BLOCK)
                        showFormatSheet = false
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
        }
    }

    // Link Dialog
    if (showLinkDialog) {
        AlertDialog(
            onDismissRequest = { showLinkDialog = false },
            title = { Text(ClarityStrings.memoLink) },
            text = {
                OutlinedTextField(
                    value = linkInput,
                    onValueChange = { linkInput = it },
                    placeholder = { Text(ClarityStrings.memoLinkUrl) },
                    singleLine = true,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        store.memoToggleMark(memo.documentId, 0, null, selStart, selEnd, MemoMarkKind.LINK, linkInput)
                        linkInput = ""
                        showLinkDialog = false
                    },
                ) { Text(ClarityStrings.memoLink) }
            },
            dismissButton = {
                TextButton(onClick = { showLinkDialog = false }) { Text(ClarityStrings.signinCancel) }
            },
        )
    }

    // Blocking Unsaved Dialog (ONLY when banners 3–6 prevent saving/journaling per spec §1.7)
    if (showUnsavedDialog) {
        AlertDialog(
            onDismissRequest = { showUnsavedDialog = false },
            title = { Text(ClarityStrings.docUnsavedTitle) },
            text = { Text(ClarityStrings.docUnsavedBody) },
            confirmButton = {
                TextButton(
                    onClick = {
                        showUnsavedDialog = false
                        onClose()
                    },
                ) { Text(ClarityStrings.docActionDiscardClose, color = colors.danger) }
            },
            dismissButton = {
                Row {
                    TextButton(
                        onClick = {
                            showUnsavedDialog = false
                            exportMarkdown()
                        },
                    ) { Text(ClarityStrings.docActionExportMine) }
                    TextButton(onClick = { showUnsavedDialog = false }) { Text(ClarityStrings.docActionKeepOpen) }
                }
            },
        )
    }
}

@Composable
private fun NativeFlowMirrorEditText(
    flow: MemoFlow,
    revision: ULong,
    editable: Boolean,
    palette: ClarityPalette,
    onSelectionChanged: (Int, Int) -> Unit,
    onReplace: (Int, Int, String) -> Unit,
) {
    val styled = remember(flow, revision, palette) {
        buildSpannableFromFlow(flow, palette)
    }
    var syncing by remember { mutableStateOf(false) }
    var lastSyncedText by remember { mutableStateOf(flow.text) }

    AndroidView(
        factory = { ctx ->
            object : EditText(ctx) {
                override fun onSelectionChanged(selStart: Int, selEnd: Int) {
                    super.onSelectionChanged(selStart, selEnd)
                    if (!syncing) {
                        onSelectionChanged(selStart.coerceAtLeast(0), selEnd.coerceAtLeast(0))
                    }
                }
            }.apply {
                background = null
                gravity = Gravity.TOP or Gravity.START
                setPadding(0, 0, 0, 0)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
                setLineSpacing(0f, 1.45f)
                setTextColor(palette.textPrimary.toArgb())
                inputType = EditorInfo.TYPE_CLASS_TEXT or
                    EditorInfo.TYPE_TEXT_FLAG_MULTI_LINE or
                    EditorInfo.TYPE_TEXT_FLAG_CAP_SENTENCES
                isFocusable = editable
                isFocusableInTouchMode = editable
                isCursorVisible = editable
                syncing = true
                setText(styled)
                lastSyncedText = flow.text
                syncing = false

                addTextChangedListener(
                    object : TextWatcher {
                        override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                        override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                        override fun afterTextChanged(s: Editable?) {
                            if (syncing || !editable || s == null) return
                            // Defer remote/local diff submission while IME composition span is active.
                            val hasComposing = android.view.inputmethod.BaseInputConnection.getComposingSpanStart(s) >= 0
                            if (hasComposing) return
                            val curr = s.toString()
                            val prev = lastSyncedText
                            if (curr == prev) return
                            var prefix = 0
                            val minLen = minOf(prev.length, curr.length)
                            while (prefix < minLen && prev[prefix] == curr[prefix]) prefix++
                            var prevEnd = prev.length
                            var currEnd = curr.length
                            while (prevEnd > prefix && currEnd > prefix && prev[prevEnd - 1] == curr[currEnd - 1]) {
                                prevEnd--
                                currEnd--
                            }
                            lastSyncedText = curr
                            onReplace(prefix, prevEnd, curr.substring(prefix, currEnd))
                        }
                    },
                )
            }
        },
        update = { editText ->
            editText.isFocusable = editable
            editText.isFocusableInTouchMode = editable
            editText.isCursorVisible = editable
            editText.setTextColor(palette.textPrimary.toArgb())
            val composing = editText.text?.let {
                android.view.inputmethod.BaseInputConnection.getComposingSpanStart(it) >= 0
            } ?: false
            if (!composing && (editText.text?.toString() != flow.text || lastSyncedText != flow.text)) {
                val savedStart = editText.selectionStart.coerceAtLeast(0)
                val savedEnd = editText.selectionEnd.coerceAtLeast(0)
                syncing = true
                editText.setText(styled)
                val maxLen = editText.text?.length ?: 0
                editText.setSelection(savedStart.coerceAtMost(maxLen), savedEnd.coerceAtMost(maxLen))
                lastSyncedText = flow.text
                syncing = false
            }
        },
        modifier = Modifier.fillMaxWidth(),
    )
}

internal fun buildSpannableFromFlow(flow: MemoFlow, palette: ClarityPalette): SpannableStringBuilder {
    val sb = SpannableStringBuilder(flow.text)
    val len = sb.length
    val primaryArgb = palette.textPrimary.toArgb()
    val secondaryArgb = palette.textSecondary.toArgb()
    val accentArgb = palette.accent.toArgb()
    val raisedArgb = palette.surfaceRaised.toArgb()
    val highlightArgb = palette.warning.copy(alpha = 0.28f).toArgb()

    for (p in flow.paragraphs) {
        val pStart = p.start.toInt().coerceIn(0, len)
        val pEnd = p.end.toInt().coerceIn(pStart, len)
        if (pEnd > pStart) {
            when (p.kind) {
                MemoNodeKind.HEADING -> {
                    val spSize = when (p.attributes.level?.toInt() ?: 1) {
                        1 -> 24
                        2 -> 20
                        3 -> 18
                        else -> 16
                    }
                    sb.setSpan(AbsoluteSizeSpan(spSize, true), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(StyleSpan(Typeface.BOLD), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                MemoNodeKind.CODE_BLOCK -> {
                    sb.setSpan(TypefaceSpan("monospace"), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(AbsoluteSizeSpan(14, true), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(BackgroundColorSpan(raisedArgb), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                else -> {}
            }
            if (p.list.isNotEmpty()) {
                val deepest = p.list.last()
                val marker = if (!p.showMarker) {
                    ""
                } else if (deepest.kind == MemoNodeKind.ORDERED_LIST) {
                    "${deepest.start + deepest.index.toInt()}."
                } else {
                    "\u2022"
                }
                val indentPx = 40 * p.list.size
                sb.setSpan(
                    ListMarkerSpan(indentPx = indentPx, marker = marker, color = secondaryArgb),
                    pStart,
                    pEnd,
                    Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
            }
            if (p.quoteDepth > 0u) {
                sb.setSpan(
                    QuoteBarSpan(stripeWidthPx = 6, gapWidthPx = 18, color = accentArgb),
                    pStart,
                    pEnd,
                    Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
                sb.setSpan(ForegroundColorSpan(secondaryArgb), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }
        var runPos = pStart
        for (run in p.runs) {
            val runEnd = (runPos + run.text.length).coerceIn(runPos, len)
            if (runEnd > runPos && run.marks.isNotEmpty()) {
                for (m in run.marks) {
                    val span: Any = when (m.kind) {
                        MemoMarkKind.BOLD -> StyleSpan(Typeface.BOLD)
                        MemoMarkKind.ITALIC -> StyleSpan(Typeface.ITALIC)
                        MemoMarkKind.UNDERLINE -> UnderlineSpan()
                        MemoMarkKind.STRIKE -> StrikethroughSpan()
                        MemoMarkKind.CODE -> TypefaceSpan("monospace")
                        MemoMarkKind.HIGHLIGHT -> BackgroundColorSpan(highlightArgb)
                        MemoMarkKind.LINK -> ForegroundColorSpan(accentArgb)
                    }
                    sb.setSpan(span, runPos, runEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    if (m.kind == MemoMarkKind.LINK) {
                        sb.setSpan(UnderlineSpan(), runPos, runEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    } else if (m.kind == MemoMarkKind.CODE) {
                        sb.setSpan(BackgroundColorSpan(raisedArgb), runPos, runEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    }
                }
            }
            runPos = runEnd
        }
    }
    if (len > 0) {
        sb.setSpan(ForegroundColorSpan(primaryArgb), 0, 0, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
    }
    return sb
}

@Composable
private fun MemoTableSegmentView(
    table: MemoSegment.Table,
    editable: Boolean,
    onCellChanged: (Int, Int, String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val rowsByIdx = table.cells.groupBy { it.row }.toSortedMap()
    val colCount = rowsByIdx.values.maxOfOrNull { it.size } ?: 0
    val useEqualWeights = colCount in 1..4

    val containerMod = Modifier
        .fillMaxWidth()
        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
        .let { if (useEqualWeights) it else it.horizontalScroll(rememberScrollState()) }

    Column(modifier = containerMod) {
        rowsByIdx.values.forEachIndexed { rIdx, rowCells ->
            if (rIdx > 0) HorizontalDivider(color = colors.separator)
            Row(
                modifier = Modifier
                    .then(if (useEqualWeights) Modifier.fillMaxWidth() else Modifier)
                    .height(IntrinsicSize.Min),
            ) {
                rowCells.sortedBy { it.column }.forEachIndexed { cIdx, cell ->
                    if (cIdx > 0) {
                        Box(
                            modifier = Modifier
                                .fillMaxHeight()
                                .width(1.dp)
                                .background(colors.separator),
                        )
                    }
                    val cellFlatIndex = table.cells.indexOf(cell)
                    var cellText by remember(cell.flow.text) { mutableStateOf(cell.flow.text) }
                    val cellMod = if (useEqualWeights) {
                        Modifier.weight(1f).fillMaxHeight()
                    } else {
                        Modifier.width(150.dp).fillMaxHeight()
                    }
                    Box(
                        modifier = cellMod
                            .background(if (cell.header) colors.surfaceRaised else colors.surfaceCanvas)
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                    ) {
                        if (editable) {
                            BasicTextField(
                                value = cellText,
                                onValueChange = { next ->
                                    val prevLen = cellText.length
                                    cellText = next
                                    if (cellFlatIndex >= 0) {
                                        onCellChanged(cellFlatIndex, prevLen, next)
                                    }
                                },
                                textStyle = type.docBody.copy(
                                    color = colors.textPrimary,
                                    fontWeight = if (cell.header) FontWeight.SemiBold else FontWeight.Normal,
                                ),
                                cursorBrush = SolidColor(colors.accent),
                                modifier = Modifier.fillMaxWidth(),
                            )
                        } else {
                            Text(
                                text = cellText,
                                style = type.docBody.copy(
                                    fontWeight = if (cell.header) FontWeight.SemiBold else FontWeight.Normal,
                                ),
                                color = colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }
    }
}

private class ListMarkerSpan(
    private val indentPx: Int,
    private val marker: String,
    private val color: Int,
) : LeadingMarginSpan {
    override fun getLeadingMargin(first: Boolean): Int = indentPx

    override fun drawLeadingMargin(
        c: Canvas,
        p: Paint,
        x: Int,
        dir: Int,
        top: Int,
        baseline: Int,
        bottom: Int,
        text: CharSequence,
        start: Int,
        end: Int,
        first: Boolean,
        layout: Layout?,
    ) {
        if (!first) return
        val prevColor = p.color
        val prevStyle = p.style
        p.color = color
        p.style = Paint.Style.FILL
        val drawX = x + dir * (indentPx - 28).coerceAtLeast(8)
        c.drawText(marker, drawX.toFloat(), baseline.toFloat(), p)
        p.color = prevColor
        p.style = prevStyle
    }
}

private class QuoteBarSpan(
    private val stripeWidthPx: Int,
    private val gapWidthPx: Int,
    private val color: Int,
) : LeadingMarginSpan {
    override fun getLeadingMargin(first: Boolean): Int = stripeWidthPx + gapWidthPx

    override fun drawLeadingMargin(
        c: Canvas,
        p: Paint,
        x: Int,
        dir: Int,
        top: Int,
        baseline: Int,
        bottom: Int,
        text: CharSequence,
        start: Int,
        end: Int,
        first: Boolean,
        layout: Layout?,
    ) {
        val prevColor = p.color
        val prevStyle = p.style
        p.color = color
        p.style = Paint.Style.FILL
        c.drawRect(
            x.toFloat(),
            top.toFloat(),
            (x + dir * stripeWidthPx).toFloat(),
            bottom.toFloat(),
            p,
        )
        p.color = prevColor
        p.style = prevStyle
    }
}

@Composable
private fun MemoStatusPill(
    memo: ActiveMemoState,
    showLabel: Boolean,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val (icon, label, tint) = when {
        memo.closingBlocked || memo.status.banner == CollabBanner.DOCUMENT_DELETED || memo.status.banner == CollabBanner.UNAVAILABLE ->
            Triple(ClarityIcon.StatusAlert, ClarityStrings.docStatusProblem, colors.danger)
        memo.status.viewOnly || memo.status.banner == CollabBanner.SINGLE_EDITOR || memo.status.banner == CollabBanner.NO_EDIT_PERMISSION ->
            Triple(ClarityIcon.DocViewOnly, ClarityStrings.docStatusViewOnly, colors.textTertiary)
        memo.status.phase == CollabPhase.OFFLINE ->
            Triple(ClarityIcon.DocOffline, ClarityStrings.docStatusOffline, colors.warning)
        memo.status.save == CollabSaveState.DELAYED ->
            Triple(ClarityIcon.DocSaveDelayed, ClarityStrings.docStatusSaveDelayed, colors.warning)
        memo.status.save == CollabSaveState.SAVING ->
            Triple(ClarityIcon.DocSaving, ClarityStrings.docStatusSaving, colors.textTertiary)
        memo.status.phase == CollabPhase.CONNECTING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusConnecting, colors.textTertiary)
        memo.status.phase == CollabPhase.LOADING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusLoading, colors.textTertiary)
        memo.status.phase == CollabPhase.RECONNECTING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusReconnecting, colors.textTertiary)
        else ->
            Triple(ClarityIcon.DocSaved, ClarityStrings.docStatusSaved, colors.textTertiary)
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        ClarityIconView(icon = icon, size = 15.dp, tint = tint, contentDescription = label)
        if (showLabel) {
            Text(text = label, style = type.secondary, color = tint, maxLines = 1)
        }
    }
}

@Composable
private fun MemoRecoveryBanner(
    banner: CollabBanner,
    onExport: () -> Unit,
    onReload: () -> Unit,
    onRetry: () -> Unit,
    onOpenBrowser: () -> Unit,
    onClose: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val isDanger = when (banner) {
        CollabBanner.DOCUMENT_DELETED,
        CollabBanner.UNAVAILABLE,
        CollabBanner.EDITS_NOT_SAVED,
        CollabBanner.SIZE_LIMIT,
        CollabBanner.CONTENT_REFUSED,
        CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS,
        -> true
        else -> false
    }
    val text = when (banner) {
        CollabBanner.DOCUMENT_DELETED -> ClarityStrings.docBannerDeleted
        CollabBanner.UNAVAILABLE -> ClarityStrings.docBannerUnavailable
        CollabBanner.EDITS_NOT_SAVED -> ClarityStrings.docBannerNotSaved
        CollabBanner.SIZE_LIMIT -> ClarityStrings.docBannerSizeLimit
        CollabBanner.CONTENT_REFUSED -> ClarityStrings.docBannerChangeRefused
        CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS -> ClarityStrings.docBannerAccessChanged
        CollabBanner.SINGLE_EDITOR -> ClarityStrings.docBannerSingleEditor
        CollabBanner.NO_EDIT_PERMISSION -> ClarityStrings.docBannerNoEditAccess
        CollabBanner.ROOM_FULL -> ClarityStrings.docBannerFull
        CollabBanner.OFFLINE -> ClarityStrings.docBannerOffline
        CollabBanner.JOURNAL_RESTORED -> ClarityStrings.docBannerRestored
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceRaised)
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
    ) {
        ClarityIconView(
            icon = ClarityIcon.StatusAlert,
            size = 16.dp,
            tint = if (isDanger) colors.danger else colors.warning,
        )
        Text(
            text = text,
            style = type.bodySmall,
            color = colors.textPrimary,
            modifier = Modifier.weight(1f),
        )
        when (banner) {
            CollabBanner.DOCUMENT_DELETED -> {
                TextButton(onClick = onExport) { Text(ClarityStrings.docActionExportMine, color = colors.accent) }
                TextButton(onClick = onClose) { Text(ClarityStrings.inspectorClose, color = colors.accent) }
            }
            CollabBanner.UNAVAILABLE -> {
                TextButton(onClick = onOpenBrowser) { Text(ClarityStrings.docOpenInBrowser, color = colors.accent) }
                TextButton(onClick = onClose) { Text(ClarityStrings.inspectorClose, color = colors.accent) }
            }
            CollabBanner.EDITS_NOT_SAVED, CollabBanner.SIZE_LIMIT -> {
                TextButton(onClick = onExport) { Text(ClarityStrings.docActionExportMine, color = colors.accent) }
                TextButton(onClick = onReload) { Text(ClarityStrings.docActionReloadSaved, color = colors.accent) }
            }
            CollabBanner.CONTENT_REFUSED -> {
                TextButton(onClick = onReload) { Text(ClarityStrings.docActionReloadSaved, color = colors.accent) }
            }
            CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS -> {
                TextButton(onClick = onExport) { Text(ClarityStrings.docActionExportMine, color = colors.accent) }
                TextButton(onClick = onReload) { Text(ClarityStrings.docActionDiscard, color = colors.accent) }
            }
            CollabBanner.SINGLE_EDITOR -> {
                TextButton(onClick = onRetry) { Text(ClarityStrings.docActionTryAgain, color = colors.accent) }
            }
            CollabBanner.ROOM_FULL -> {
                TextButton(onClick = onRetry) { Text(ClarityStrings.docActionRetryNow, color = colors.accent) }
            }
            else -> {}
        }
    }
}

@Composable
private fun PaletteActionButton(
    icon: ClarityIcon,
    label: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(34.dp)
            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
            .clickable(enabled = enabled, onClick = onClick),
    ) {
        ClarityIconView(
            icon = icon,
            size = 16.dp,
            tint = if (enabled) colors.textPrimary else colors.textTertiary,
            contentDescription = label,
        )
    }
}

@Composable
private fun PhoneAccessoryButton(
    icon: ClarityIcon,
    label: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(44.dp)
            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
            .clickable(enabled = enabled, onClick = onClick),
    ) {
        ClarityIconView(
            icon = icon,
            size = 18.dp,
            tint = if (enabled) colors.textPrimary else colors.textTertiary,
            contentDescription = label,
        )
    }
}

@Composable
private fun FormatChip(label: String, onClick: () -> Unit) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Text(text = label, style = type.rowTitle, color = colors.textPrimary)
    }
}

private fun collaboratorInitials(name: String): String {
    val parts = name.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
    return when {
        parts.size >= 2 -> (parts.first().first().toString() + parts.last().first().toString()).uppercase()
        parts.size == 1 -> parts.first().take(2).uppercase()
        else -> "?"
    }
}

private fun parseHexColorOrDefault(raw: String, fallback: Color): Color =
    runCatching { Color(android.graphics.Color.parseColor(raw)) }.getOrDefault(fallback)
