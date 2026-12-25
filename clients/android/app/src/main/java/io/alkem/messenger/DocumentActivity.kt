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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import io.alkem.messenger.core.ActiveAlkemioStoreHolder
import io.alkem.messenger.design.AlkemioClarityTheme
import io.alkem.messenger.ui.ClarityBreakpoint
import io.alkem.messenger.ui.collab.MemoEditorScreen
import io.alkem.messenger.ui.collab.WhiteboardViewerScreen
import uniffi.alkemio_ffi.DocumentKind
import java.util.UUID

/**
 * Dedicated Android Tablet Document Activity (`sw >= 600dp`, spec §1.2):
 * One Android Recents entry per open Memo (`android:documentLaunchMode="intoExisting"` +
 * `Intent.FLAG_ACTIVITY_NEW_DOCUMENT`), sharing the live [io.alkem.messenger.core.AlkemioStore]
 * session via ref-counted surface holders and flushing unsynced local journals on [onStop].
 */
class DocumentActivity : ComponentActivity() {

    private val surfaceHolderId: String = "doc-activity:${UUID.randomUUID()}"
    private var documentId by mutableStateOf("")
    private var documentKind by mutableStateOf(DocumentKind.MEMO)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val store = ActiveAlkemioStoreHolder.current
        if (store == null || !store.isStoreActive || !bindDocumentIntent(intent, store)) {
            finish()
            return
        }

        val isTablet = ClarityBreakpoint.isTabletDeviceClass(this)

        setContent {
            val uiState by store.uiState.collectAsState()
            val currentDocId = documentId
            val currentKind = documentKind
            val memo = uiState.openMemos[currentDocId]
            val board = uiState.openBoards[currentDocId]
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
                    if (currentKind == DocumentKind.WHITEBOARD && board != null) {
                        WhiteboardViewerScreen(
                            board = board,
                            store = store,
                            isTablet = isTablet,
                            onClose = {
                                store.closeWhiteboardDocument(currentDocId)
                                finishAndRemoveTask()
                            },
                        )
                    } else if (memo != null) {
                        MemoEditorScreen(
                            memo = memo,
                            store = store,
                            isTablet = isTablet,
                            onClose = {
                                store.closeMemoDocument(currentDocId, surfaceHolder = surfaceHolderId)
                                finishAndRemoveTask()
                            },
                        )
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val store = ActiveAlkemioStoreHolder.current ?: return
        if (!store.isStoreActive) return
        bindDocumentIntent(intent, store)
    }

    private fun bindDocumentIntent(
        incoming: Intent?,
        store: io.alkem.messenger.core.AlkemioStore,
    ): Boolean {
        val nextId = incoming?.getStringExtra(EXTRA_DOCUMENT_ID).orEmpty().trim()
        if (nextId.isEmpty()) return false
        val nextKind = if (incoming?.getStringExtra(EXTRA_DOCUMENT_KIND) == KIND_WHITEBOARD) {
            DocumentKind.WHITEBOARD
        } else {
            DocumentKind.MEMO
        }
        val initialTitle = incoming?.getStringExtra(EXTRA_DOCUMENT_TITLE)
        val initialUrl = incoming?.getStringExtra(EXTRA_DOCUMENT_URL)
        val handoverToken = incoming?.getStringExtra(EXTRA_HANDOVER_HOLDER_ID)
        val isTablet = ClarityBreakpoint.isTabletDeviceClass(this)

        if (documentId.isNotBlank() && (documentId != nextId || documentKind != nextKind)) {
            if (documentKind == DocumentKind.WHITEBOARD) {
                store.closeWhiteboardDocument(documentId)
            } else {
                store.closeMemoDocument(documentId, surfaceHolder = surfaceHolderId)
            }
        }

        documentId = nextId
        documentKind = nextKind

        if (nextKind == DocumentKind.WHITEBOARD) {
            store.openWhiteboardDocument(
                documentId = nextId,
                title = initialTitle,
                browserUrl = initialUrl,
                openInlineInPhoneShell = false,
                intent = if (isTablet) uniffi.alkemio_ffi.DocumentIntent.EDIT else uniffi.alkemio_ffi.DocumentIntent.VIEW,
            )
        } else {
            store.openMemoDocument(
                documentId = nextId,
                title = initialTitle,
                browserUrl = initialUrl,
                openInlineInPhoneShell = false,
                surfaceHolder = surfaceHolderId,
            )
            if (!handoverToken.isNullOrBlank()) {
                store.releaseMemoHandover(nextId, handoverToken)
            }
        }
        return true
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
                ActiveAlkemioStoreHolder.current?.closeMemoDocument(
                    documentId = documentId,
                    surfaceHolder = surfaceHolderId,
                )
            }
        }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_DOCUMENT_ID = "alkemio_document_id"
        const val EXTRA_DOCUMENT_KIND = "alkemio_document_kind"
        const val EXTRA_DOCUMENT_TITLE = "alkemio_document_title"
        const val EXTRA_DOCUMENT_URL = "alkemio_document_url"
        const val EXTRA_HANDOVER_HOLDER_ID = "alkemio_handover_holder_id"
        const val KIND_MEMO = "memo"
        const val KIND_WHITEBOARD = "whiteboard"

        fun createLaunchIntent(
            context: Context,
            documentId: String,
            title: String?,
            url: String?,
            kind: DocumentKind = DocumentKind.MEMO,
            handoverHolderId: String? = null,
        ): Intent = Intent(context, DocumentActivity::class.java).apply {
            val kindSlug = if (kind == DocumentKind.WHITEBOARD) KIND_WHITEBOARD else KIND_MEMO
            data = Uri.parse("alkemio-doc://$kindSlug/$documentId")
            putExtra(EXTRA_DOCUMENT_ID, documentId)
            putExtra(EXTRA_DOCUMENT_KIND, kindSlug)
            putExtra(EXTRA_DOCUMENT_TITLE, title)
            putExtra(EXTRA_DOCUMENT_URL, url)
            if (!handoverHolderId.isNullOrBlank()) {
                putExtra(EXTRA_HANDOVER_HOLDER_ID, handoverHolderId)
            }
            // Omit FLAG_ACTIVITY_MULTIPLE_TASK so android:documentLaunchMode="intoExisting"
            // reuses the existing Recents task for this exact document URI.
            addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT)
        }
    }
}
