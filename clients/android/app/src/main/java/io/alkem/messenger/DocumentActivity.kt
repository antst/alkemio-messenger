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
import io.alkem.messenger.ui.collab.MemoEditorScreen

/**
 * Dedicated Android Tablet Document Activity (`sw >= 600dp`, spec §1.2):
 * One Android Recents entry per open Memo (`android:documentLaunchMode="intoExisting"` +
 * `Intent.FLAG_ACTIVITY_NEW_DOCUMENT`), sharing the live [io.alkem.messenger.core.AlkemioStore]
 * session and flushing unsynced local journals on [onStop].
 */
class DocumentActivity : ComponentActivity() {

    private var documentId: String = ""

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        documentId = intent?.getStringExtra(EXTRA_DOCUMENT_ID).orEmpty()
        val initialTitle = intent?.getStringExtra(EXTRA_DOCUMENT_TITLE)
        val initialUrl = intent?.getStringExtra(EXTRA_DOCUMENT_URL)
        val store = ActiveAlkemioStoreHolder.current
        if (documentId.isBlank() || store == null || !store.isStoreActive) {
            finish()
            return
        }

        store.openMemoDocument(
            documentId = documentId,
            title = initialTitle,
            browserUrl = initialUrl,
            openInlineInPhoneShell = false,
        )

        val isTablet = resources.configuration.smallestScreenWidthDp >= 600
        setContent {
            val uiState by store.uiState.collectAsState()
            val memo = uiState.openMemos[documentId]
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
                    if (memo != null) {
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
        ActiveAlkemioStoreHolder.current?.flushOpenMemoJournals()
    }

    override fun onDestroy() {
        if (isFinishing && documentId.isNotBlank()) {
            ActiveAlkemioStoreHolder.current?.closeMemoDocument(documentId)
        }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_DOCUMENT_ID = "alkemio_document_id"
        const val EXTRA_DOCUMENT_TITLE = "alkemio_document_title"
        const val EXTRA_DOCUMENT_URL = "alkemio_document_url"

        fun createLaunchIntent(
            context: Context,
            documentId: String,
            title: String?,
            url: String?,
        ): Intent = Intent(context, DocumentActivity::class.java).apply {
            data = Uri.parse("alkemio-doc://$documentId")
            putExtra(EXTRA_DOCUMENT_ID, documentId)
            putExtra(EXTRA_DOCUMENT_TITLE, title)
            putExtra(EXTRA_DOCUMENT_URL, url)
            // Omit FLAG_ACTIVITY_MULTIPLE_TASK so android:documentLaunchMode="intoExisting"
            // reuses the existing Recents task for this exact document URI.
            addFlags(Intent.FLAG_ACTIVITY_NEW_DOCUMENT)
        }
    }
}
