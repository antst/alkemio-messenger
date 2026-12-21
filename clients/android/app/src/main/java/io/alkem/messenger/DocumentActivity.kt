package io.alkem.messenger

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import io.alkem.messenger.core.ActiveAlkemioStoreHolder
import io.alkem.messenger.design.AlkemioClarityTheme
import io.alkem.messenger.ui.ClarityBreakpoint
import io.alkem.messenger.ui.collab.MemoEditorScreen
import io.alkem.messenger.ui.collab.WhiteboardViewerScreen
import uniffi.alkemio_ffi.DocumentKind

/**
 * Dedicated Android Tablet Document Activity (`sw >= 600dp`, spec §1.2):
 * One Android Recents entry per open Memo (`android:documentLaunchMode="intoExisting"` +
 * `Intent.FLAG_ACTIVITY_NEW_DOCUMENT`), sharing the live [io.alkem.messenger.core.AlkemioStore]
 * session and flushing unsynced local journals on [onStop].
 */
class DocumentActivity : ComponentActivity() {

    private var documentId: String = ""
    private var documentKind: DocumentKind = DocumentKind.MEMO

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        documentId = intent?.getStringExtra(EXTRA_DOCUMENT_ID).orEmpty()
        documentKind = if (intent?.getStringExtra(EXTRA_DOCUMENT_KIND) == KIND_WHITEBOARD) {
            DocumentKind.WHITEBOARD
        } else {
            DocumentKind.MEMO
        }
        val initialTitle = intent?.getStringExtra(EXTRA_DOCUMENT_TITLE)
        val initialUrl = intent?.getStringExtra(EXTRA_DOCUMENT_URL)
        val store = ActiveAlkemioStoreHolder.current
        if (documentId.isBlank() || store == null || !store.isStoreActive) {
            finish()
            return
        }

        val isTablet = ClarityBreakpoint.isTabletDeviceClass(this)
        if (documentKind == DocumentKind.WHITEBOARD) {
            store.openWhiteboardDocument(
                documentId = documentId,
                title = initialTitle,
                browserUrl = initialUrl,
                openInlineInPhoneShell = false,
                intent = if (isTablet) uniffi.alkemio_ffi.DocumentIntent.EDIT else uniffi.alkemio_ffi.DocumentIntent.VIEW,
            )
        } else {
            store.openMemoDocument(
                documentId = documentId,
                title = initialTitle,
                browserUrl = initialUrl,
                openInlineInPhoneShell = false,
            )
        }

        setContent {
            val uiState by store.uiState.collectAsState()
            val memo = uiState.openMemos[documentId]
            val board = uiState.openBoards[documentId]
            AlkemioClarityTheme(
                appearance = uiState.appPreferences.appearance,
                highContrast = uiState.highContrastEnabled,
                useMobileTypography = !isTablet,
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .statusBarsPadding()
                        .navigationBarsPadding(),
                ) {
                    if (documentKind == DocumentKind.WHITEBOARD && board != null) {
                        WhiteboardViewerScreen(
                            board = board,
                            store = store,
                            isTablet = isTablet,
                            onClose = {
                                store.closeWhiteboardDocument(documentId)
                                finishAndRemoveTask()
                            },
                        )
                    } else if (memo != null) {
                        MemoEditorScreen(
                            memo = memo,
                            store = store,
                            isTablet = isTablet,
                            onClose = {
                                store.closeMemoDocument(documentId)
                                finishAndRemoveTask()
                            },
                        )
                    }
                }
            }
        }
    }

    override fun onStop() {
        super.onStop()
        if (documentKind == DocumentKind.MEMO) {
            ActiveAlkemioStoreHolder.current?.flushOpenMemoJournals()
        }
    }

    override fun onDestroy() {
        if (isFinishing && documentId.isNotBlank()) {
            if (documentKind == DocumentKind.WHITEBOARD) {
                ActiveAlkemioStoreHolder.current?.closeWhiteboardDocument(documentId)
            } else {
                ActiveAlkemioStoreHolder.current?.closeMemoDocument(documentId)
            }
        }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_DOCUMENT_ID = "alkemio_document_id"
        const val EXTRA_DOCUMENT_KIND = "alkemio_document_kind"
        const val EXTRA_DOCUMENT_TITLE = "alkemio_document_title"
        const val EXTRA_DOCUMENT_URL = "alkemio_document_url"
        const val KIND_MEMO = "memo"
        const val KIND_WHITEBOARD = "whiteboard"

        fun createLaunchIntent(
            context: Context,
            documentId: String,
            title: String?,
            url: String?,
            kind: DocumentKind = DocumentKind.MEMO,
        ): Intent = Intent(context, DocumentActivity::class.java).apply {
            val kindSlug = if (kind == DocumentKind.WHITEBOARD) KIND_WHITEBOARD else KIND_MEMO
            data = Uri.parse("alkemio-doc://$kindSlug/$documentId")
            putExtra(EXTRA_DOCUMENT_ID, documentId)
            putExtra(EXTRA_DOCUMENT_KIND, kindSlug)
            putExtra(EXTRA_DOCUMENT_TITLE, title)
            putExtra(EXTRA_DOCUMENT_URL, url)
            // Omit FLAG_ACTIVITY_MULTIPLE_TASK so android:documentLaunchMode="intoExisting"
            // reuses the existing Recents task for this exact document URI.
            addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT)
        }
    }
}
