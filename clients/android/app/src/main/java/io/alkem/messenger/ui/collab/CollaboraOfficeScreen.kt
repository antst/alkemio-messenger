package io.alkem.messenger.ui.collab

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import io.alkem.messenger.core.ActiveDiscussionState
import io.alkem.messenger.core.ActiveWopiDocumentState
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.ui.spaces.DiscussionPanel
import io.alkem.messenger.ui.spaces.PhoneDiscussionBottomSheet
import io.alkem.messenger.ui.spaces.ReturnStrip
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiTimelineItem

/**
 * Full-screen isolated Collabora Office (`WOPI`) WebView surface (`ADR-0018`).
 *
 * Security & Lifecycle invariants:
 * - Hardened `WebSettings` (`allowFileAccess = false`, `allowContentAccess = false`,
 *   `mixedContentMode = MIXED_CONTENT_NEVER_ALLOW`, `saveFormData = false`).
 * - Exact-origin allowlist enforced via [WopiNavigationPolicy]: only `session.editorUrl`'s
 *   exact `scheme + host + port` loads in the WebView; `file:`/`javascript:`/`content:`/`data:`
 *   are blocked; external `https:` links hand off to the OS browser ONLY on user-initiated
 *   main-frame gestures (`request.isForMainFrame && request.hasGesture()`).
 * - `"Open in browser"` uses ONLY the canonical Alkemio web URL (`wopi.safeOpenInBrowserUrl`)
 *   and NEVER exposes `session.editorUrl` (which embeds the WOPI `access_token`).
 * - Clears WebView cache, history, form data, `WebStorage`, and ALL cookies + destroys the
 *   WebView safely inside `AndroidView(onRelease = ...)` (never while attached).
 * - Recovers cleanly from renderer crashes via `onRenderProcessGone`.
 */
@Composable
fun CollaboraOfficeScreen(
    wopi: ActiveWopiDocumentState,
    activeDiscussion: ActiveDiscussionState?,
    mediaPathCache: Map<String, String>,
    isCompact: Boolean,
    isDemoMode: Boolean,
    onClose: () -> Unit,
    onReload: () -> Unit,
    onToggleDiscussion: () -> Unit,
    onOpenLink: (String) -> Unit = {},
    onDiscussionComposerChanged: (String) -> Unit,
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    var webLoadError by remember(wopi.documentId, wopi.reloadNonce) { mutableStateOf<String?>(null) }

    val docIcon = when (wopi.docType) {
        DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
        else -> ClarityIcon.DocOfficeText
    }
    val typeLabel = when (wopi.docType) {
        DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityStrings.officeTypeDrawing
        else -> ClarityStrings.officeTypeText
    }
    val safeBrowserUrl = wopi.safeOpenInBrowserUrl

    fun openExternalUrl(url: String) {
        val parsed = runCatching { Uri.parse(url) }.getOrNull() ?: return
        if (parsed.scheme?.lowercase() != "https" && parsed.scheme?.lowercase() != "http") return
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, parsed).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        if (!wopi.returnTitle.isNullOrBlank()) {
            ReturnStrip(title = wopi.returnTitle, onClick = onClose)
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
                icon = docIcon,
                size = 18.dp,
                tint = colors.accent,
            )
            Spacer(Modifier.width(4.dp))

            val session = wopi.session
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = wopi.title,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (isCompact && session != null && !session.canEdit) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .padding(top = 2.dp)
                            .clip(CircleShape)
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 8.dp, vertical = 2.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.DocViewOnly,
                            size = 11.dp,
                            tint = colors.textSecondary,
                        )
                        Text(
                            text = ClarityStrings.officeViewOnly,
                            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.textSecondary,
                            maxLines = 1,
                        )
                    }
                } else {
                    Text(
                        text = typeLabel,
                        style = type.badge,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            if (!isCompact && session != null && !session.canEdit) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceRaised)
                        .border(1.dp, colors.separator, CircleShape)
                        .padding(horizontal = 9.dp, vertical = 5.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.DocViewOnly,
                        size = 13.dp,
                        tint = colors.textSecondary,
                    )
                    Text(
                        text = ClarityStrings.officeViewOnly,
                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textSecondary,
                        maxLines = 1,
                    )
                }
            }

            // Open in browser button: ONLY shown when canonical web URL is present (NEVER session.editorUrl!)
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

            // Overflow menu (`⋯`): manual Reload lives inside `⋯` (§3.5)
            var showOfficeMoreMenu by remember { mutableStateOf(false) }
            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable { showOfficeMoreMenu = true }
                        .semantics { contentDescription = ClarityStrings.timelineMoreActions },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionMore,
                        size = 18.dp,
                        tint = colors.textSecondary,
                    )
                }
                DropdownMenu(
                    expanded = showOfficeMoreMenu,
                    onDismissRequest = { showOfficeMoreMenu = false },
                    containerColor = colors.surfaceOverlay,
                ) {
                    DropdownMenuItem(
                        text = { Text(ClarityStrings.officeReload, style = type.bodySmall, color = colors.textPrimary) },
                        leadingIcon = { ClarityIconView(icon = ClarityIcon.StatusRefresh, size = 16.dp, tint = colors.textSecondary) },
                        onClick = {
                            showOfficeMoreMenu = false
                            webLoadError = null
                            onReload()
                        },
                    )
                }
            }

            // Discussion toggle when a discussion room is attached (>= 48 dp touch target)
            if (!wopi.discussionRoomId.isNullOrBlank()) {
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
                            .background(if (wopi.showDiscussion) colors.surfaceSelected else colors.surfaceRaised)
                            .border(
                                1.dp,
                                if (wopi.showDiscussion) colors.accent else colors.separator,
                                CircleShape,
                            )
                            .padding(horizontal = 10.dp, vertical = 7.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.SpacesDiscussion,
                            size = 15.dp,
                            tint = if (wopi.showDiscussion) colors.accent else colors.textPrimary,
                        )
                        if (!isCompact) {
                            Text(
                                text = ClarityStrings.spacesDiscussion,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = if (wopi.showDiscussion) colors.accent else colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            ) {
                val effectiveError = wopi.errorMessage ?: webLoadError
                val session = wopi.session
                when {
                    wopi.isLoading && session == null -> {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier.align(Alignment.Center),
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(26.dp),
                                strokeWidth = 2.dp,
                                color = colors.accent,
                            )
                            Text(
                                text = ClarityStrings.officeConnecting,
                                style = type.secondary,
                                color = colors.textSecondary,
                            )
                        }
                    }
                    !effectiveError.isNullOrBlank() -> {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .align(Alignment.Center)
                                .padding(ClaritySpace.s24.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.StatusAlert,
                                size = 28.dp,
                                tint = colors.warning,
                            )
                            Text(
                                text = ClarityStrings.officeLoadFailed,
                                style = type.rowTitle,
                                color = colors.textPrimary,
                            )
                            Text(
                                text = ClarityStrings.officeFallbackUnavailable,
                                style = type.secondary,
                                color = colors.textSecondary,
                                textAlign = TextAlign.Center,
                            )
                            if (effectiveError != ClarityStrings.officeLoadFailed && effectiveError != ClarityStrings.officeFallbackUnavailable) {
                                Text(
                                    text = effectiveError,
                                    style = type.caption,
                                    color = colors.textSecondary,
                                    textAlign = TextAlign.Center,
                                )
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                Button(
                                    onClick = {
                                        webLoadError = null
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
                    session != null && isDemoMode -> {
                        DemoCollaboraOfficeCanvas(
                            wopi = wopi,
                            typeLabel = typeLabel,
                            canEdit = session.canEdit,
                            editDeniedReason = session.editDeniedReason,
                        )
                    }
                    session != null -> {
                        IsolatedWopiWebView(
                            editorUrl = session.editorUrl,
                            reloadNonce = wopi.reloadNonce,
                            onExternalBrowserUrl = ::openExternalUrl,
                            onLoadError = { err -> webLoadError = err },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }

            // Tablet docked right-hand Discussion column
            if (!isCompact && wopi.showDiscussion && activeDiscussion != null) {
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

    // Phone 3-step height Discussion bottom sheet over Collabora Office
    if (isCompact && wopi.showDiscussion && activeDiscussion != null) {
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

private fun cleanupEphemeralWopiWebView(view: WebView) {
    runCatching {
        view.stopLoading()
        view.clearHistory()
        view.clearCache(true)
        view.clearFormData()
        view.loadUrl("about:blank")
        view.destroy()
    }
    runCatching {
        WebStorage.getInstance().deleteAllData()
    }
    runCatching {
        val cm = CookieManager.getInstance()
        cm.removeAllCookies(null)
        cm.flush()
    }
}

@Suppress("DEPRECATION")
@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun IsolatedWopiWebView(
    editorUrl: String,
    reloadNonce: Long,
    onExternalBrowserUrl: (String) -> Unit,
    onLoadError: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var lastLoadedKey by remember { mutableStateOf<Pair<String, Long>?>(null) }

    AndroidView(
        factory = { ctx ->
            WebView(ctx).apply {
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.allowFileAccess = false
                settings.allowContentAccess = false
                settings.allowFileAccessFromFileURLs = false
                settings.allowUniversalAccessFromFileURLs = false
                settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                settings.saveFormData = false
                settings.databaseEnabled = false
                settings.setSupportMultipleWindows(false)
                settings.javaScriptCanOpenWindowsAutomatically = false
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(
                        view: WebView?,
                        request: WebResourceRequest?,
                    ): Boolean {
                        val url = request?.url?.toString()
                        val isMainFrame = request?.isForMainFrame == true
                        val isUserInitiated = request?.hasGesture() == true
                        return when (
                            val decision = WopiNavigationPolicy.evaluate(
                                sessionEditorUrl = editorUrl,
                                targetUrl = url,
                                isMainFrame = isMainFrame,
                                isUserInitiated = isUserInitiated,
                            )
                        ) {
                            WopiNavDecision.AllowInWebView -> false
                            is WopiNavDecision.OpenInExternalBrowser -> {
                                onExternalBrowserUrl(decision.url)
                                true
                            }
                            is WopiNavDecision.Block -> true
                        }
                    }

                    override fun onReceivedError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        error: WebResourceError?,
                    ) {
                        if (request?.isForMainFrame == true) {
                            onLoadError(error?.description?.toString() ?: ClarityStrings.officeLoadFailed)
                        }
                    }

                    override fun onRenderProcessGone(
                        view: WebView?,
                        detail: RenderProcessGoneDetail?,
                    ): Boolean {
                        onLoadError(ClarityStrings.officeLoadFailed)
                        return true
                    }
                }
            }
        },
        update = { view ->
            val key = editorUrl to reloadNonce
            if (lastLoadedKey != key) {
                lastLoadedKey = key
                view.loadUrl(editorUrl)
            }
        },
        onRelease = { view ->
            cleanupEphemeralWopiWebView(view)
        },
        modifier = modifier,
    )
}

/**
 * Deterministic preview canvas used ONLY in Demo / Visual QA mode where no live Collabora server runs.
 */
@Composable
private fun DemoCollaboraOfficeCanvas(
    wopi: ActiveWopiDocumentState,
    typeLabel: String,
    canEdit: Boolean,
    editDeniedReason: String?,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxSize()
            .background(colors.surfaceSidebar)
            .padding(ClaritySpace.s16.dp),
    ) {
        if (!canEdit && !editDeniedReason.isNullOrBlank()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                    .padding(horizontal = 12.dp, vertical = 9.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.DocViewOnly,
                    size = 15.dp,
                    tint = colors.textSecondary,
                )
                Text(
                    text = editDeniedReason,
                    style = type.caption,
                    color = colors.textSecondary,
                )
            }
        }

        // Document sheet surface
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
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
                    text = wopi.title,
                    style = type.title,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = typeLabel,
                    style = type.badge,
                    color = colors.textSecondary,
                )
            }
            HorizontalDivider(color = colors.separator)
            if (wopi.docType == DocumentKind.OFFICE_SHEET) {
                val rows = listOf(
                    listOf("Workstream", "Owner", "Status", "Target"),
                    listOf("Urban Mobility Pilot", "M. Lindholm", "In Review", "Q2"),
                    listOf("Community Energy Grid", "S. Patel", "Active", "Q2"),
                    listOf("Circular Packaging", "L. Rossi", "Draft", "Q3"),
                )
                rows.forEachIndexed { rIdx, cols ->
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(if (rIdx == 0) colors.surfaceRaised else colors.surfaceCanvas)
                            .border(1.dp, colors.separator)
                            .padding(horizontal = 8.dp, vertical = 7.dp),
                    ) {
                        cols.forEach { cell ->
                            Text(
                                text = cell,
                                style = if (rIdx == 0) type.caption.copy(fontWeight = FontWeight.SemiBold) else type.caption,
                                color = colors.textPrimary,
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            } else {
                Text(
                    text = "Collabora Office document preview ready for review with attached Discussion alongside.",
                    style = type.body,
                    color = colors.textPrimary,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "1. Confirm milestone timeline with regional leads.\n2. Align shared budget assumptions before the stage review.\n3. Capture open comments in the attached Discussion drawer.",
                    style = type.bodySmall,
                    color = colors.textSecondary,
                )
            }
        }
    }
}
