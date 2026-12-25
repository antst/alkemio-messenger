package io.alkem.messenger.ui.collab

import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.text.Editable
import android.text.Layout
import android.text.SpanWatcher
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.TextWatcher
import android.text.style.AbsoluteSizeSpan
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.LineBackgroundSpan
import android.text.style.LineHeightSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.text.style.UnderlineSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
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
import androidx.compose.foundation.layout.sizeIn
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.FileProvider
import androidx.core.graphics.ColorUtils
import io.alkem.messenger.core.ActiveMemoState
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityPalette
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.CLARITY_MEMO_FLOW_INPUT_TYPE
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.ClarityUrlKeyboardOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.CollabBanner
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.Collaborator
import uniffi.alkemio_ffi.MemoFlow
import uniffi.alkemio_ffi.MemoMarkKind
import uniffi.alkemio_ffi.MemoNodeKind
import uniffi.alkemio_ffi.MemoPoint
import uniffi.alkemio_ffi.MemoSegment
import uniffi.alkemio_ffi.MemoSelection
import java.io.File

/**
 * Native Android Collaborative Memo Editor (`WP-COLLAB-1b`):
 * - Tablet (`isTablet = true`): 52 dp Clarity header + floating formatting palette + centered 680 dp measure + `memo`-scoped Ctrl chords.
 * - Phone (`isTablet = false`): Compact header (3 avatars, icon-only status) + 44 dp keyboard accessory bar + `Aa` format sheet.
 * - Native `EditText` (`SpannableStringBuilder`) Flow Mirror per flow segment with inline remote carets,
 *   IME composition lifecycle sync, full-width code blocks, 3 dp quote bars, Compose table segments, and all 11 banners.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MemoEditorScreen(
    memo: ActiveMemoState,
    store: AlkemioStore,
    isTablet: Boolean,
    onClose: () -> Unit,
    onPopout: (() -> Unit)? = null,
    isDocked: Boolean = false,
    discussionCount: Int? = null,
    isDiscussionVisible: Boolean = false,
    onToggleDiscussion: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()

    var showOverflowMenu by remember { mutableStateOf(false) }
    var showFormatSheet by remember { mutableStateOf(false) }
    var showLinkDialog by remember { mutableStateOf(false) }
    var linkInput by remember { mutableStateOf("") }
    var showFindBar by remember { mutableStateOf(false) }
    var showUnsavedDialog by remember { mutableStateOf(false) }
    var renamingTitle by remember { mutableStateOf(false) }
    var renameInput by remember(memo.title) { mutableStateOf(memo.title) }
    var activeSegment by remember { mutableIntStateOf(0) }
    var selStart by remember { mutableIntStateOf(0) }
    var selEnd by remember { mutableIntStateOf(0) }
    var isEditorFocused by remember(memo.documentId) { mutableStateOf(false) }

    fun handleBackOrClose() {
        if (memo.closingBlocked) {
            showUnsavedDialog = true
        } else {
            onClose()
        }
    }

    BackHandler(onBack = ::handleBackOrClose)

    fun shareFile(filename: String, mimeType: String, bytes: ByteArray) {
        scope.launch {
            val uriResult = withContext(Dispatchers.IO) {
                runCatching {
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
                    store.setErrorBanner(ClarityStrings.docExportFailed)
                }
            }.onFailure {
                store.setErrorBanner(ClarityStrings.docExportFailed)
            }
        }
    }

    fun exportMarkdown() {
        store.memoExportMarkdownAsync(memo.documentId) { md ->
            val safeName = memo.title.replace(Regex("[^a-zA-Z0-9._-]+"), "-") + ".md"
            shareFile(safeName, "text/markdown", md.toByteArray(Charsets.UTF_8))
        }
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

    // `memo`-scoped hardware keyboard shortcuts (`Ctrl+K`, `Ctrl+E`, `Ctrl+F`, `Ctrl+B/I/U`, `Ctrl+Z/Y`, `Shift+Enter`)
    // scoped strictly inside the Memo editor so they never clash with `app`-scoped Quick Switcher (`Ctrl+K`).
    val keyModifier = Modifier.onPreviewKeyEvent { ev ->
        if (ev.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
        if (ev.key == Key.Enter && ev.isShiftPressed && !ev.isCtrlPressed) {
            if (memo.status.editable) {
                store.memoInsertHardBreak(memo.documentId, activeSegment, null, selEnd)
            }
            return@onPreviewKeyEvent true
        }
        if (!ev.isCtrlPressed) return@onPreviewKeyEvent false
        when {
            ev.key == Key.B && ev.isShiftPressed -> {
                store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.BLOCKQUOTE)
                true
            }
            ev.key == Key.B -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.BOLD)
                true
            }
            ev.key == Key.I -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.ITALIC)
                true
            }
            ev.key == Key.U -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.UNDERLINE)
                true
            }
            ev.key == Key.S && ev.isShiftPressed -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.STRIKE)
                true
            }
            ev.key == Key.E && ev.isShiftPressed -> {
                exportPdf()
                true
            }
            ev.key == Key.E -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.CODE)
                true
            }
            ev.key == Key.H && ev.isShiftPressed -> {
                store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.HIGHLIGHT)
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
        // ---- Clarity Header (1-row docked header per §2, or 52 dp full-screen header) ----
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .height(ClarityLayout.headerHeight.dp)
                .padding(horizontal = 10.dp),
        ) {
            if (!isDocked) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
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
            }

            if (isTablet) {
                ClarityIconView(
                    icon = ClarityIcon.DocMemo,
                    size = 16.dp,
                    tint = colors.accentText,
                )
            }

            Column(modifier = Modifier.weight(1f)) {
                if (renamingTitle && memo.canRename) {
                    BasicTextField(
                        value = renameInput,
                        onValueChange = { renameInput = it },
                        singleLine = true,
                        textStyle = type.rowTitle.copy(color = colors.textPrimary),
                        cursorBrush = SolidColor(colors.accent),
                        keyboardOptions = ClarityProseKeyboardOptions,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r4.dp))
                            .background(colors.surfaceRaised)
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                } else {
                    Text(
                        text = memo.title,
                        style = if (isDocked) type.rowTitle else type.title,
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
                if (isTablet && !isDocked) {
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
                    Text(ClarityStrings.mediaSave, color = colors.accentText)
                }
            }

            // Presence Stack (up to 3 avatars in docked header & phone, up to 5 in full-screen tablet)
            val maxAvatars = if (isTablet && !isDocked) 5 else 3
            val collaborators = memo.snapshot.collaborators
            if (collaborators.isNotEmpty()) {
                Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) {
                    collaborators.take(maxAvatars).forEach { col ->
                        val colColor = parseHexColorOrDefault(col.color, colors.accent)
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(26.dp)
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
                                .size(26.dp)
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

            // Status Pill (ADR-0014)
            MemoStatusPill(memo = memo, showLabel = isTablet)

            // Attached Discussion (n) toggle stays in the Memo header at every width (§2)
            if (onToggleDiscussion != null) {
                val discLabel = if (discussionCount != null && discussionCount > 0) {
                    "${ClarityStrings.spacesDiscussion} ($discussionCount)"
                } else {
                    ClarityStrings.spacesDiscussion
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onToggleDiscussion),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (isDiscussionVisible) colors.surfaceSelected else colors.surfaceRaised)
                            .border(
                                1.dp,
                                if (isDiscussionVisible) colors.accent else colors.separator,
                                CircleShape,
                            )
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.SpacesDiscussion,
                            size = 14.dp,
                            tint = if (isDiscussionVisible) colors.accentText else colors.textSecondary,
                        )
                        Text(
                            text = discLabel,
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = if (isDiscussionVisible) colors.accentText else colors.textPrimary,
                            maxLines = 1,
                        )
                    }
                }
            }

            if (onPopout != null) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onPopout),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.DocPopOut,
                        size = 17.dp,
                        tint = colors.accentText,
                        contentDescription = ClarityStrings.spacesMemoPopout,
                    )
                }
            }

            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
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

            if (isDocked) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = ::handleBackOrClose),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 17.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.inspectorClose,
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

        // ---- Refusal / Operation Status Toast Banner (A4) ----
        val statusMsg = memo.statusMessage
        if (!statusMsg.isNullOrBlank() && banner == null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceRaised)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 6.dp),
            ) {
                ClarityIconView(ClarityIcon.StatusAlert, size = 15.dp, tint = colors.warning)
                Text(
                    text = statusMsg,
                    style = type.bodySmall,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .clickable { store.memoClearStatusMessage(memo.documentId) },
                ) {
                    ClarityIconView(ClarityIcon.ActionClose, size = 14.dp, tint = colors.textSecondary)
                }
            }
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
                    keyboardOptions = ClaritySearchKeyboardOptions,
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
                        top = if (isTablet && memo.status.editable && isEditorFocused) 64.dp else 16.dp,
                        bottom = 40.dp,
                        start = if (isTablet) 24.dp else 16.dp,
                        end = if (isTablet) 24.dp else 16.dp,
                    ),
            ) {
                Column(
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                    modifier = Modifier
                        .widthIn(max = ClarityLayout.textMeasure.dp)
                        .fillMaxWidth(),
                ) {
                    // A10: Empty Memo ALWAYS renders an editable flow editor (segment 0).
                    val effectiveSegments: List<MemoSegment> = if (memo.snapshot.segments.isEmpty()) {
                        listOf(MemoSegment.Flow(MemoFlow(text = "", paragraphs = emptyList())))
                    } else {
                        memo.snapshot.segments
                    }

                    effectiveSegments.forEachIndexed { segIdx, seg ->
                        when (seg) {
                            is MemoSegment.Flow -> {
                                val segmentCollaborators = memo.snapshot.collaborators.filter { peer ->
                                    val head = peer.selection?.head
                                    head != null && head.segment.toInt() == segIdx && head.cell == null
                                }
                                NativeFlowMirrorEditText(
                                    flow = seg.flow,
                                    revision = memo.snapshot.revision,
                                    resyncNonce = memo.resyncNonce,
                                    lastCompletedEditSeq = memo.lastCompletedEditSeq,
                                    nextEditSeq = { store.nextMemoEditSeq(memo.documentId) },
                                    editable = memo.status.editable,
                                    isTablet = isTablet,
                                    palette = colors,
                                    collaborators = segmentCollaborators,
                                    onSelectionChanged = { s, e ->
                                        activeSegment = segIdx
                                        selStart = s
                                        selEnd = e
                                        store.memoSetSelection(
                                            memo.documentId,
                                            MemoSelection(
                                                anchor = MemoPoint(segIdx.toUInt(), null, s.toUInt()),
                                                head = MemoPoint(segIdx.toUInt(), null, e.toUInt()),
                                            ),
                                        )
                                    },
                                    onTextEdit = { start, end, inserted, baseRev, baseText, editSeq ->
                                        store.memoApplyTextEdit(
                                            documentId = memo.documentId,
                                            segment = segIdx,
                                            cell = null,
                                            anchorOffset = start,
                                            headOffset = end,
                                            text = inserted,
                                            baseRevision = baseRev,
                                            baseText = baseText,
                                            clientEditSeq = editSeq,
                                        )
                                    },
                                    onFocusChanged = { focused -> isEditorFocused = focused },
                                )
                            }
                            is MemoSegment.Table -> {
                                MemoTableSegmentView(
                                    table = seg,
                                    revision = memo.snapshot.revision,
                                    editable = memo.status.editable,
                                    resyncNonce = memo.resyncNonce,
                                    lastCompletedEditSeq = memo.lastCompletedEditSeq,
                                    nextEditSeq = { store.nextMemoEditSeq(memo.documentId) },
                                    onCellDiff = { cellIdx, lo, hi, inserted, baseRev, baseText, editSeq ->
                                        store.memoApplyTextEdit(
                                            documentId = memo.documentId,
                                            segment = segIdx,
                                            cell = cellIdx,
                                            anchorOffset = lo,
                                            headOffset = hi,
                                            text = inserted,
                                            baseRevision = baseRev,
                                            baseText = baseText,
                                            clientEditSeq = editSeq,
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }

            // Tablet Floating Formatting Palette appears ONLY while editor has focus (§2)
            if (isTablet && memo.status.editable && isEditorFocused) {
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
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.BOLD)
                        }
                        PaletteActionButton(ClarityIcon.MemoItalic, ClarityStrings.memoItalic) {
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.ITALIC)
                        }
                        PaletteActionButton(ClarityIcon.MemoUnderline, ClarityStrings.memoUnderline) {
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.UNDERLINE)
                        }
                        PaletteActionButton(ClarityIcon.MemoStrikethrough, ClarityStrings.memoStrikethrough) {
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.STRIKE)
                        }
                        PaletteActionButton(ClarityIcon.MemoCode, ClarityStrings.memoInlineCode) {
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.CODE)
                        }
                        PaletteActionButton(ClarityIcon.MemoHighlight, ClarityStrings.memoHighlight) {
                            store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.HIGHLIGHT)
                        }
                        PaletteActionButton(ClarityIcon.MemoBulletList, ClarityStrings.memoBulletList) {
                            store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.BULLET_LIST)
                        }
                        PaletteActionButton(ClarityIcon.MemoNumberedList, ClarityStrings.memoNumberedList) {
                            store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.ORDERED_LIST)
                        }
                        PaletteActionButton(ClarityIcon.MemoQuote, ClarityStrings.memoQuote) {
                            store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.BLOCKQUOTE)
                        }
                        PaletteActionButton(ClarityIcon.MemoCodeBlock, ClarityStrings.memoCodeBlock) {
                            store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.CODE_BLOCK)
                        }
                        PaletteActionButton(ClarityIcon.MessageLink, ClarityStrings.memoLink) { showLinkDialog = true }
                        PaletteActionButton(ClarityIcon.MemoTable, ClarityStrings.memoTable) {
                            store.memoInsertTable(memo.documentId, 3, 3, selEnd)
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
                    store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.BOLD)
                }
                PhoneAccessoryButton(ClarityIcon.MemoItalic, ClarityStrings.memoItalic) {
                    store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.ITALIC)
                }
                PhoneAccessoryButton(ClarityIcon.MemoBulletList, ClarityStrings.memoBulletList) {
                    store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.BULLET_LIST)
                }
                PhoneAccessoryButton(ClarityIcon.MemoNumberedList, ClarityStrings.memoNumberedList) {
                    store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.ORDERED_LIST)
                }
                PhoneAccessoryButton(ClarityIcon.MessageLink, ClarityStrings.memoLink) { showLinkDialog = true }
                PhoneAccessoryButton(ClarityIcon.MemoTable, ClarityStrings.memoTable) {
                    store.memoInsertTable(memo.documentId, 3, 3, selEnd)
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
                        store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.PARAGRAPH)
                        showFormatSheet = false
                    }
                    (1..4).forEach { lvl ->
                        FormatChip("H$lvl") {
                            store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.HEADING, lvl.toUInt())
                            showFormatSheet = false
                        }
                    }
                    FormatChip(ClarityStrings.memoQuote) {
                        store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.BLOCKQUOTE)
                        showFormatSheet = false
                    }
                    FormatChip(ClarityIcon.MemoCodeBlock.let { ClarityStrings.memoCodeBlock }) {
                        store.memoApplyBlockStyle(memo.documentId, activeSegment, selEnd, MemoNodeKind.CODE_BLOCK)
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
                    keyboardOptions = ClarityUrlKeyboardOptions,
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        store.memoToggleMark(memo.documentId, activeSegment, null, selStart, selEnd, MemoMarkKind.LINK, linkInput)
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

internal fun stripTrailingNewlineForDisplay(text: String): String =
    if (text.endsWith('\n')) text.dropLast(1) else text

private fun remapCaretOffset(oldText: String, newText: String, oldPos: Int): Int {
    var prefix = 0
    val minLen = minOf(oldText.length, newText.length)
    while (prefix < minLen && oldText[prefix] == newText[prefix]) prefix++
    var oldEnd = oldText.length
    var newEnd = newText.length
    while (oldEnd > prefix && newEnd > prefix && oldText[oldEnd - 1] == newText[newEnd - 1]) {
        oldEnd--
        newEnd--
    }
    return when {
        oldPos <= prefix -> oldPos
        oldPos >= oldEnd -> (oldPos + (newEnd - oldEnd)).coerceIn(0, newText.length)
        else -> newEnd.coerceIn(0, newText.length)
    }
}

private class FlowEditBridgeState(
    var editable: Boolean,
    var palette: ClarityPalette,
    var collaborators: List<Collaborator>,
    var nextEditSeq: () -> Long,
    var onSelectionChanged: (Int, Int) -> Unit,
    var onTextEdit: (Int, Int, String, ULong, String, Long) -> Unit,
) {
    var syncing: Boolean = false
    var appliedRevision: ULong = ULong.MAX_VALUE
    var appliedResyncNonce: Long = -1L
    var appliedPalette: ClarityPalette? = null
    var lastSubmittedText: String = ""
    var submittedEditSeq: Long = 0L
    var composingActive: Boolean = false
    var compositionBaseText: String = ""
    var compositionBaseRevision: ULong = 0u
    var pendingStyledSnapshot: SpannableStringBuilder? = null
    var pendingDisplayText: String? = null
    var pendingRevision: ULong = 0u
    var pendingResyncNonce: Long = 0L
}

private class FlowMirrorEditText(
    context: Context,
) : EditText(context) {

    var bridge: FlowEditBridgeState? = null

    private val density = context.resources.displayMetrics.density
    private val caretPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val pillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val pillTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = android.graphics.Color.WHITE
        textSize = 11f * density
        typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
    }

    private val spanWatcher = object : SpanWatcher {
        override fun onSpanAdded(text: Spannable?, what: Any?, start: Int, end: Int) {
            val b = bridge ?: return
            if (isComposingObject(what) && !b.composingActive) {
                b.composingActive = true
                b.compositionBaseText = b.lastSubmittedText
                b.compositionBaseRevision = b.appliedRevision
            }
        }

        override fun onSpanRemoved(text: Spannable?, what: Any?, start: Int, end: Int) {
            val b = bridge ?: return
            if (isComposingObject(what) && b.composingActive) {
                commitFinishedCompositionIfNeeded()
            }
        }

        override fun onSpanChanged(text: Spannable?, what: Any?, ostart: Int, oend: Int, nstart: Int, nend: Int) {}

        private fun isComposingObject(what: Any?): Boolean =
            what != null && text?.let {
                (it.getSpanFlags(what) and Spannable.SPAN_COMPOSING) != 0
            } == true
    }

    init {
        background = null
        gravity = Gravity.TOP or Gravity.START
        setPadding(0, 0, 0, 0)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
        setLineSpacing(0f, 1.15f)
        inputType = CLARITY_MEMO_FLOW_INPUT_TYPE

        addTextChangedListener(
            object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    val b = bridge ?: return
                    if (b.syncing || !b.editable || s == null) return
                    val hasComposing = BaseInputConnection.getComposingSpanStart(s) >= 0
                    if (hasComposing) {
                        if (!b.composingActive) {
                            b.composingActive = true
                            b.compositionBaseText = b.lastSubmittedText
                            b.compositionBaseRevision = b.appliedRevision
                        }
                        return
                    }
                    if (b.composingActive) {
                        commitFinishedCompositionIfNeeded()
                        return
                    }
                    submitDiffFrom(b.lastSubmittedText, s.toString(), b.appliedRevision)
                }
            },
        )
    }

    fun installSpanWatcher() {
        val editable = text ?: return
        editable.removeSpan(spanWatcher)
        editable.setSpan(spanWatcher, 0, editable.length, Spannable.SPAN_INCLUSIVE_INCLUSIVE)
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? {
        val base = super.onCreateInputConnection(outAttrs) ?: return null
        return object : InputConnectionWrapper(base, true) {
            override fun finishComposingText(): Boolean {
                val res = super.finishComposingText()
                commitFinishedCompositionIfNeeded()
                return res
            }

            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                val res = super.commitText(text, newCursorPosition)
                val curr = getText()
                if (curr != null && BaseInputConnection.getComposingSpanStart(curr) < 0 && bridge?.composingActive == true) {
                    commitFinishedCompositionIfNeeded()
                }
                return res
            }
        }
    }

    override fun onSelectionChanged(selStart: Int, selEnd: Int) {
        super.onSelectionChanged(selStart, selEnd)
        val b = bridge ?: return
        val curr = text
        if (b.composingActive && curr != null && BaseInputConnection.getComposingSpanStart(curr) < 0) {
            commitFinishedCompositionIfNeeded()
        }
        if (!b.syncing) {
            b.onSelectionChanged(selStart.coerceAtLeast(0), selEnd.coerceAtLeast(0))
        }
    }

    override fun onFocusChanged(focused: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        super.onFocusChanged(focused, direction, previouslyFocusedRect)
        if (!focused && bridge?.composingActive == true) {
            commitFinishedCompositionIfNeeded()
        }
    }

    private fun commitFinishedCompositionIfNeeded() {
        val b = bridge ?: return
        if (!b.composingActive) return
        b.composingActive = false
        val curr = text?.toString().orEmpty()
        val base = b.compositionBaseText
        val baseRev = b.compositionBaseRevision
        if (b.editable && curr != base) {
            submitDiffFrom(base, curr, baseRev)
            // Wait for our newly submitted edit to complete before applying deferred remote snapshot (A-B5).
            b.pendingStyledSnapshot = null
            b.pendingDisplayText = null
            return
        }
        // Apply any remote snapshot that arrived while IME composition was active (A9).
        val pendingStyled = b.pendingStyledSnapshot
        val pendingText = b.pendingDisplayText
        if (pendingStyled != null && pendingText != null) {
            b.pendingStyledSnapshot = null
            b.pendingDisplayText = null
            applyAuthoritativeSnapshot(pendingStyled, pendingText, b.pendingRevision, b.pendingResyncNonce)
        }
    }

    private fun submitDiffFrom(prev: String, curr: String, baseRevision: ULong) {
        val b = bridge ?: return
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
        val seq = b.nextEditSeq()
        b.submittedEditSeq = seq
        b.lastSubmittedText = curr
        b.onTextEdit(prefix, prevEnd, curr.substring(prefix, currEnd), baseRevision, prev, seq)
    }

    fun applyAuthoritativeSnapshot(
        styled: SpannableStringBuilder,
        displayText: String,
        revision: ULong,
        resyncNonce: Long,
    ) {
        val b = bridge ?: return
        val currentEditable = text
        val currentStr = currentEditable?.toString().orEmpty()
        val savedStart = selectionStart.coerceAtLeast(0)
        val savedEnd = selectionEnd.coerceAtLeast(0)
        b.syncing = true
        if (currentEditable != null && currentStr == displayText) {
            // Preserve exact caret & IME session on formatting-only or confirmed local edits (A3)!
            val oldSpans = currentEditable.getSpans(0, currentEditable.length, Any::class.java)
            for (sp in oldSpans) {
                val flags = currentEditable.getSpanFlags(sp)
                val isSystemOrComposing = (flags and Spannable.SPAN_COMPOSING) != 0 || sp === spanWatcher
                if (!isSystemOrComposing && (sp is android.text.style.CharacterStyle ||
                        sp is android.text.style.ParagraphStyle)
                ) {
                    currentEditable.removeSpan(sp)
                }
            }
            for (sp in styled.getSpans(0, styled.length, Any::class.java)) {
                val st = styled.getSpanStart(sp)
                val en = styled.getSpanEnd(sp)
                val fl = styled.getSpanFlags(sp)
                if (st in 0..currentEditable.length && en in st..currentEditable.length) {
                    currentEditable.setSpan(sp, st, en, fl)
                }
            }
        } else {
            val mappedStart = remapCaretOffset(currentStr, displayText, savedStart)
            val mappedEnd = remapCaretOffset(currentStr, displayText, savedEnd)
            setText(styled)
            val maxLen = text?.length ?: 0
            setSelection(mappedStart.coerceIn(0, maxLen), mappedEnd.coerceIn(0, maxLen))
        }
        installSpanWatcher()
        b.lastSubmittedText = displayText
        b.appliedRevision = revision
        b.appliedResyncNonce = resyncNonce
        b.syncing = false
        invalidate()
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        val b = bridge ?: return
        val textLayout = layout ?: return
        val totalLen = text?.length ?: 0
        if (totalLen <= 0) return

        // Android Visual QA #1 + Android #6: Draw pixel-exact inline remote collaborator caret
        // (offset -1.5 dp left of glyph edge) preserving each collaborator's hue in Dark Mode
        // (lifted toward white for >= 4.5:1 contrast against dark canvas)!
        val isDarkTheme = b.palette.isDark
        for (peer in b.collaborators) {
            val head = peer.selection?.head ?: continue
            val offset = head.offset.toInt().coerceIn(0, totalLen)
            val line = textLayout.getLineForOffset(offset)
            val x = (paddingLeft + textLayout.getPrimaryHorizontal(offset) - 1.5f * density)
                .coerceIn(paddingLeft.toFloat(), (width - paddingRight - 2 * density).coerceAtLeast(paddingLeft.toFloat()))
            val lineTop = (paddingTop + textLayout.getLineTop(line)).toFloat()
            val lineBottom = (paddingTop + textLayout.getLineBottom(line)).toFloat()
            val caretHeight = (lineBottom - lineTop).coerceAtLeast(18f * density)
            val pillColor = parseHexColorOrDefault(peer.color, b.palette.accent).toArgb()
            val barColor = if (isDarkTheme) {
                ColorUtils.blendARGB(pillColor, android.graphics.Color.WHITE, 0.42f)
            } else {
                pillColor
            }

            caretPaint.color = barColor
            val barWidth = 2f * density
            canvas.drawRect(x, lineTop, x + barWidth, lineTop + caretHeight, caretPaint)

            val label = peer.name.trim()
            if (label.isNotEmpty()) {
                val padH = 5f * density
                val pillHeight = 17f * density
                val textW = pillTextPaint.measureText(label)
                val pillW = textW + padH * 2f
                val maxPillLeft = (width - paddingRight - pillW).coerceAtLeast(0f)
                val pillLeft = x.coerceIn(0f, maxPillLeft)
                val pillTop = if (lineTop >= pillHeight + 2f * density) {
                    lineTop - pillHeight - 1f * density
                } else {
                    lineBottom + 2f * density
                }
                pillPaint.color = pillColor
                val rect = RectF(pillLeft, pillTop, pillLeft + pillW, pillTop + pillHeight)
                canvas.drawRoundRect(rect, 3f * density, 3f * density, pillPaint)
                val fm = pillTextPaint.fontMetrics
                val baseline = pillTop + (pillHeight - (fm.descent - fm.ascent)) / 2f - fm.ascent
                canvas.drawText(label, pillLeft + padH, baseline, pillTextPaint)
            }
        }
    }
}

@Composable
private fun NativeFlowMirrorEditText(
    flow: MemoFlow,
    revision: ULong,
    resyncNonce: Long,
    lastCompletedEditSeq: Long,
    nextEditSeq: () -> Long,
    editable: Boolean,
    isTablet: Boolean,
    palette: ClarityPalette,
    collaborators: List<Collaborator>,
    onSelectionChanged: (Int, Int) -> Unit,
    onTextEdit: (Int, Int, String, ULong, String, Long) -> Unit,
    onFocusChanged: (Boolean) -> Unit = {},
) {
    val density = LocalDensity.current.density
    val displayText = remember(flow.text) { stripTrailingNewlineForDisplay(flow.text) }
    val styled = remember(flow, revision, palette, isTablet, density) {
        buildSpannableFromFlow(flow, palette, density = density, isTablet = isTablet)
    }
    val bridge = remember {
        FlowEditBridgeState(
            editable = editable,
            palette = palette,
            collaborators = collaborators,
            nextEditSeq = nextEditSeq,
            onSelectionChanged = onSelectionChanged,
            onTextEdit = onTextEdit,
        )
    }

    AndroidView(
        factory = { ctx ->
            FlowMirrorEditText(ctx).apply {
                this.bridge = bridge
                setTextColor(palette.textPrimary.toArgb())
                isFocusable = editable
                isFocusableInTouchMode = editable
                isCursorVisible = editable
                setOnFocusChangeListener { _, hasFocus -> onFocusChanged(hasFocus) }
                applyAuthoritativeSnapshot(styled, displayText, revision, resyncNonce)
                bridge.appliedPalette = palette
            }
        },
        update = { editText ->
            // A2: Always refresh mutable bridge fields so Loading -> Live transitions become editable immediately!
            bridge.editable = editable
            bridge.palette = palette
            bridge.collaborators = collaborators
            bridge.nextEditSeq = nextEditSeq
            bridge.onSelectionChanged = onSelectionChanged
            bridge.onTextEdit = onTextEdit

            editText.isFocusable = editable
            editText.isFocusableInTouchMode = editable
            editText.isCursorVisible = editable
            editText.setTextColor(palette.textPrimary.toArgb())

            val composing = editText.text?.let { BaseInputConnection.getComposingSpanStart(it) >= 0 } ?: false
            val forcedResync = resyncNonce != bridge.appliedResyncNonce
            // A-B5: While local edits are still draining in the serialized queue (and none were refused),
            // do NOT overwrite the EditText with older intermediate snapshots so "abc" never reverses!
            val localEditsInFlight = bridge.submittedEditSeq > lastCompletedEditSeq && !forcedResync
            val needsSync = revision != bridge.appliedRevision ||
                forcedResync ||
                palette != bridge.appliedPalette

            if (needsSync && !localEditsInFlight) {
                if (composing) {
                    // A9: Defer remote snapshot until IME composition finishes so composed text isn't clobbered.
                    bridge.pendingStyledSnapshot = styled
                    bridge.pendingDisplayText = displayText
                    bridge.pendingRevision = revision
                    bridge.pendingResyncNonce = resyncNonce
                } else {
                    editText.applyAuthoritativeSnapshot(styled, displayText, revision, resyncNonce)
                    bridge.appliedPalette = palette
                }
            } else {
                editText.invalidate()
            }
        },
        modifier = Modifier.fillMaxWidth(),
    )
}

internal fun buildSpannableFromFlow(
    flow: MemoFlow,
    palette: ClarityPalette,
    density: Float = 2.75f,
    isTablet: Boolean = false,
): SpannableStringBuilder {
    // A7: Strip Rust's single synthetic trailing `\n` (`flow.rs:243`) for UI display.
    val displayText = stripTrailingNewlineForDisplay(flow.text)
    val sb = SpannableStringBuilder(displayText)
    val len = sb.length
    val primaryArgb = palette.textPrimary.toArgb()
    val secondaryArgb = palette.textSecondary.toArgb()
    val tertiaryArgb = palette.textTertiary.toArgb()
    val accentArgb = palette.accent.toArgb()
    val raisedArgb = palette.surfaceRaised.toArgb()
    val sepArgb = palette.separator.toArgb()
    val highlightArgb = palette.warning.copy(alpha = 0.28f).toArgb()

    fun dpPx(dp: Float): Int = (dp * density + 0.5f).toInt()

    for (p in flow.paragraphs) {
        val pStart = p.start.toInt().coerceIn(0, len)
        val pEnd = p.end.toInt().coerceIn(pStart, len)
        if (pEnd > pStart) {
            when (p.kind) {
                MemoNodeKind.HEADING -> {
                    val lvl = p.attributes.level?.toInt() ?: 1
                    val spSize = when (lvl) {
                        1 -> if (isTablet) 24 else 26
                        2 -> if (isTablet) 19 else 20
                        3 -> if (isTablet) 16 else 18
                        else -> if (isTablet) 15 else 16
                    }
                    sb.setSpan(AbsoluteSizeSpan(spSize, true), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(StyleSpan(Typeface.BOLD), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    val (topSpace, bottomSpace, minLinePx) = when (lvl) {
                        // Generous clearance below H1 so inline remote caret pill on paragraph 1 never overlaps H1.
                        1 -> Triple(dpPx(2f), dpPx(18f), dpPx(if (isTablet) 30f else 34f))
                        2 -> Triple(dpPx(16f), dpPx(4f), dpPx(24f))
                        3 -> Triple(dpPx(12f), dpPx(4f), dpPx(22f))
                        else -> Triple(dpPx(10f), dpPx(3f), dpPx(20f))
                    }
                    sb.setSpan(
                        BlockVerticalSpacingSpan(pStart, pEnd, topSpace, bottomSpace, minLinePx),
                        pStart,
                        pEnd,
                        Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
                MemoNodeKind.CODE_BLOCK -> {
                    sb.setSpan(TypefaceSpan("monospace"), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(AbsoluteSizeSpan(13, true), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(LeadingMarginSpan.Standard(dpPx(12f)), pStart, pEnd, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                    sb.setSpan(
                        CodeBlockBoxSpan(
                            spanStart = pStart,
                            spanEnd = pEnd,
                            fillColor = raisedArgb,
                            borderColor = sepArgb,
                            radiusPx = dpPx(6f).toFloat(),
                            padVPx = dpPx(6f),
                        ),
                        pStart,
                        pEnd,
                        Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                    sb.setSpan(
                        BlockVerticalSpacingSpan(pStart, pEnd, dpPx(10f), dpPx(10f), dpPx(20f)),
                        pStart,
                        pEnd,
                        Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
                else -> {
                    val topSp = when {
                        p.quoteDepth > 0u -> dpPx(8f)
                        p.list.isNotEmpty() -> dpPx(2f)
                        else -> dpPx(2f)
                    }
                    val botSp = when {
                        p.quoteDepth > 0u -> dpPx(8f)
                        p.list.isNotEmpty() -> dpPx(3f)
                        else -> dpPx(4f)
                    }
                    sb.setSpan(
                        BlockVerticalSpacingSpan(pStart, pEnd, topSp, botSp, dpPx(22f)),
                        pStart,
                        pEnd,
                        Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                    )
                }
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
                val indentPx = dpPx(20f) * p.list.size
                sb.setSpan(
                    ListMarkerSpan(indentPx = indentPx, marker = marker, color = secondaryArgb, density = density),
                    pStart,
                    pEnd,
                    Spannable.SPAN_EXCLUSIVE_EXCLUSIVE,
                )
            }
            if (p.quoteDepth > 0u) {
                // Clarity timeline quote bar: 3 dp wide in textTertiary, continuous across wrapped lines
                sb.setSpan(
                    QuoteBarSpan(
                        spanStart = pStart,
                        spanEnd = pEnd,
                        stripeWidthPx = dpPx(3f),
                        gapWidthPx = dpPx(12f),
                        color = tertiaryArgb,
                    ),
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
    revision: ULong,
    editable: Boolean,
    resyncNonce: Long,
    lastCompletedEditSeq: Long,
    nextEditSeq: () -> Long,
    onCellDiff: (Int, Int, Int, String, ULong, String, Long) -> Unit,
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
                    // A11 + A-B3 + B2(a) + Android #5: Strip trailing `\n`, preserve selection across
                    // echoes, share memo-wide nextEditSeq, track appliedCellRevision per cell, and emit minimal UTF-16 diffs.
                    val displayCellText = remember(cell.flow.text) { stripTrailingNewlineForDisplay(cell.flow.text) }
                    var cellValue by remember(cellFlatIndex) {
                        mutableStateOf(TextFieldValue(displayCellText, TextRange(displayCellText.length)))
                    }
                    var lastSubmitted by remember(cellFlatIndex) { mutableStateOf(displayCellText) }
                    var cellEditSeq by remember(cellFlatIndex) { mutableLongStateOf(0L) }
                    var appliedCellRevision by remember(cellFlatIndex) { mutableStateOf(revision) }
                    var lastAppliedResync by remember(cellFlatIndex) { mutableLongStateOf(resyncNonce) }

                    LaunchedEffect(displayCellText, revision, resyncNonce, lastCompletedEditSeq) {
                        val forced = resyncNonce != lastAppliedResync
                        val localInFlight = cellEditSeq > lastCompletedEditSeq && !forced
                        if (!localInFlight) {
                            if (displayCellText != cellValue.text || forced) {
                                val prev = cellValue.text
                                val mStart = remapCaretOffset(prev, displayCellText, cellValue.selection.start)
                                val mEnd = remapCaretOffset(prev, displayCellText, cellValue.selection.end)
                                cellValue = TextFieldValue(displayCellText, TextRange(mStart, mEnd))
                                lastSubmitted = displayCellText
                            }
                            appliedCellRevision = revision
                            lastAppliedResync = resyncNonce
                        }
                    }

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
                                value = cellValue,
                                onValueChange = { next ->
                                    cellValue = next
                                    if (next.composition == null && cellFlatIndex >= 0) {
                                        val clean = next.text.replace("\r\n", "\n").replace('\r', '\n')
                                        val prev = lastSubmitted
                                        if (clean != prev) {
                                            var prefix = 0
                                            val minLen = minOf(prev.length, clean.length)
                                            while (prefix < minLen && prev[prefix] == clean[prefix]) prefix++
                                            var prevEnd = prev.length
                                            var currEnd = clean.length
                                            while (prevEnd > prefix && currEnd > prefix &&
                                                prev[prevEnd - 1] == clean[currEnd - 1]
                                            ) {
                                                prevEnd--
                                                currEnd--
                                            }
                                            val inserted = clean.substring(prefix, currEnd)
                                            val nextSeq = nextEditSeq()
                                            cellEditSeq = nextSeq
                                            lastSubmitted = clean
                                            onCellDiff(cellFlatIndex, prefix, prevEnd, inserted, appliedCellRevision, prev, nextSeq)
                                        }
                                    }
                                },
                                textStyle = type.docBody.copy(
                                    color = colors.textPrimary,
                                    fontWeight = if (cell.header) FontWeight.SemiBold else FontWeight.Normal,
                                ),
                                cursorBrush = SolidColor(colors.accent),
                                keyboardOptions = ClarityProseKeyboardOptions,
                                modifier = Modifier.fillMaxWidth(),
                            )
                        } else {
                            Text(
                                text = displayCellText,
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

private class BlockVerticalSpacingSpan(
    private val spanStart: Int,
    private val spanEnd: Int,
    private val topPx: Int,
    private val bottomPx: Int,
    private val minLineHeightPx: Int,
) : LineHeightSpan {
    private var origAscent: Int = Int.MIN_VALUE
    private var origTop: Int = Int.MIN_VALUE
    private var origDescent: Int = Int.MIN_VALUE
    private var origBottom: Int = Int.MIN_VALUE

    override fun chooseHeight(
        text: CharSequence,
        start: Int,
        end: Int,
        spanstartv: Int,
        lineHeight: Int,
        fm: Paint.FontMetricsInt,
    ) {
        // Record baseline font metrics on first line of this paragraph and restore on every wrapped line
        // so Android StaticLayout never bleeds first-line topPx into subsequent wrapped lines!
        if (origAscent == Int.MIN_VALUE) {
            origAscent = fm.ascent
            origTop = fm.top
            origDescent = fm.descent
            origBottom = fm.bottom
        } else {
            fm.ascent = origAscent
            fm.top = origTop
            fm.descent = origDescent
            fm.bottom = origBottom
        }

        val currentHeight = fm.descent - fm.ascent
        if (currentHeight < minLineHeightPx) {
            val extra = minLineHeightPx - currentHeight
            val half = extra / 2
            fm.ascent -= half
            fm.top -= half
            fm.descent += (extra - half)
            fm.bottom += (extra - half)
        }
        val isFirstLine = start <= spanStart
        val isLastLine = end >= spanEnd
        if (isFirstLine && topPx > 0) {
            fm.ascent -= topPx
            fm.top -= topPx
        }
        if (isLastLine && bottomPx > 0) {
            fm.descent += bottomPx
            fm.bottom += bottomPx
        }
    }
}

private class CodeBlockBoxSpan(
    private val spanStart: Int,
    private val spanEnd: Int,
    private val fillColor: Int,
    private val borderColor: Int,
    private val radiusPx: Float,
    private val padVPx: Int,
) : LineBackgroundSpan {
    override fun drawBackground(
        canvas: Canvas,
        paint: Paint,
        left: Int,
        right: Int,
        top: Int,
        baseline: Int,
        bottom: Int,
        text: CharSequence,
        start: Int,
        end: Int,
        lineNumber: Int,
    ) {
        val prevColor = paint.color
        val prevStyle = paint.style
        val prevStroke = paint.strokeWidth
        val isFirst = start <= spanStart
        val isLast = end >= spanEnd
        val boxTop = if (isFirst) (top + padVPx / 2).toFloat() else top.toFloat()
        val boxBottom = if (isLast) (bottom - padVPx / 2).toFloat() else bottom.toFloat()
        val l = left.toFloat()
        val r = right.toFloat()

        paint.style = Paint.Style.FILL
        paint.color = fillColor
        if (isFirst && isLast) {
            val rect = RectF(l, boxTop, r, boxBottom)
            canvas.drawRoundRect(rect, radiusPx, radiusPx, paint)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 1.5f
            paint.color = borderColor
            canvas.drawRoundRect(rect, radiusPx, radiusPx, paint)
        } else {
            // Seamless multi-line code block fill with outer border only (no internal line divider)
            canvas.drawRect(l, boxTop, r, boxBottom, paint)
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 1.5f
            paint.color = borderColor
            canvas.drawLine(l, boxTop, l, boxBottom, paint)
            canvas.drawLine(r, boxTop, r, boxBottom, paint)
            if (isFirst) canvas.drawLine(l, boxTop, r, boxTop, paint)
            if (isLast) canvas.drawLine(l, boxBottom, r, boxBottom, paint)
        }
        paint.color = prevColor
        paint.style = prevStyle
        paint.strokeWidth = prevStroke
    }
}

private class ListMarkerSpan(
    private val indentPx: Int,
    private val marker: String,
    private val color: Int,
    private val density: Float,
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
        if (!first || marker.isEmpty()) return
        val prevColor = p.color
        val prevStyle = p.style
        p.color = color
        p.style = Paint.Style.FILL
        val drawX = x + dir * (indentPx - (16f * density).toInt()).coerceAtLeast((4f * density).toInt())
        c.drawText(marker, drawX.toFloat(), baseline.toFloat(), p)
        p.color = prevColor
        p.style = prevStyle
    }
}

private class QuoteBarSpan(
    private val spanStart: Int,
    private val spanEnd: Int,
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
        val barTop = if (start <= spanStart) (baseline + p.fontMetricsInt.ascent).toFloat() else top.toFloat()
        val barBottom = if (end >= spanEnd) (baseline + p.fontMetricsInt.descent).toFloat() else bottom.toFloat()
        c.drawRect(
            x.toFloat(),
            barTop,
            (x + dir * stripeWidthPx).toFloat(),
            barBottom.coerceAtLeast(barTop + 12f),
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
    val isDrainingUnsaved = memo.status.phase == CollabPhase.DRAINING &&
        memo.status.hasUnsavedEdits &&
        (memo.status.save == CollabSaveState.SAVING || memo.status.save == CollabSaveState.UNCONFIRMED)
    val (icon, label, tint) = when {
        memo.closingBlocked || memo.status.banner == CollabBanner.DOCUMENT_DELETED || memo.status.banner == CollabBanner.UNAVAILABLE ->
            Triple(ClarityIcon.StatusAlert, ClarityStrings.docStatusProblem, colors.danger)
        memo.status.viewOnly || memo.status.banner == CollabBanner.SINGLE_EDITOR || memo.status.banner == CollabBanner.NO_EDIT_PERMISSION ->
            Triple(ClarityIcon.DocViewOnly, ClarityStrings.docStatusViewOnly, colors.textSecondary)
        memo.status.phase == CollabPhase.CONNECTING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusConnecting, colors.textSecondary)
        memo.status.phase == CollabPhase.LOADING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusLoading, colors.textSecondary)
        memo.status.phase == CollabPhase.RECONNECTING ->
            Triple(ClarityIcon.StatusRefresh, ClarityStrings.docStatusReconnecting, colors.textSecondary)
        memo.status.phase == CollabPhase.OFFLINE ->
            Triple(ClarityIcon.DocOffline, ClarityStrings.docStatusOffline, colors.warning)
        memo.status.save == CollabSaveState.DELAYED ->
            Triple(ClarityIcon.DocSaveDelayed, ClarityStrings.docStatusSaveDelayed, colors.warning)
        isDrainingUnsaved ->
            Triple(ClarityIcon.DocSaving, ClarityStrings.docStatusSaving, colors.textSecondary)
        else ->
            // Match `client-web` & Apple (`d180453`): stay calmly on "Saved" while online and healthy.
            Triple(ClarityIcon.DocSaved, ClarityStrings.docStatusSaved, colors.textSecondary)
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
