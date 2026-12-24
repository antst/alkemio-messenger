package io.alkem.messenger.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.InMemoryLocalPreferencesStore
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthCallbackPayload
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.ui.shell.AdaptiveMessengerShell
import io.alkem.messenger.ui.timeline.LocalImageDecodePolicy
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog
import uniffi.alkemio_ffi.FfiAppearancePreference
import uniffi.alkemio_ffi.FfiSecureStore
import java.io.File
import java.io.FileOutputStream

/**
 * Headless native-Skia Compose Visual QA Screenshot Harness (`WP-M5b`).
 *
 * Renders pixel-accurate Light & Dark PNGs on Phone (`393×852`) and Wide Tablet (`1280×800`)
 * into `app/build/visual-qa/` (or `-Dalkemio.visualqa.outDir=...`) for `ui-qa` Double-Gate review.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VisualQaScreenshotTest {

    @get:Rule
    val composeRule = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Before
    fun enableSynchronousDecodeForScreenshots() {
        LocalImageDecodePolicy.allowSynchronousDecodeForTests = true
    }

    @After
    fun restoreProductionAsyncDecodePolicy() {
        LocalImageDecodePolicy.allowSynchronousDecodeForTests = false
    }

    private fun outDir(): File {
        val configured = System.getProperty("alkemio.visualqa.outDir")
        val dir = if (!configured.isNullOrBlank()) File(configured) else File("build/visual-qa")
        dir.mkdirs()
        return dir
    }

    private fun createSamplePreviewPng(): String {
        val file = File(tempFolder.root, "clarity-palette-preview.png")
        val bmp = Bitmap.createBitmap(640, 360, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val bgPaint = Paint().apply {
            shader = LinearGradient(
                0f,
                0f,
                640f,
                360f,
                intArrayOf(0xFF0B7285.toInt(), 0xFF09BCD4.toInt(), 0xFF2D546A.toInt()),
                null,
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawRect(0f, 0f, 640f, 360f, bgPaint)
        val cardPaint = Paint().apply {
            color = 0xEEFFFFFF.toInt()
            isAntiAlias = true
        }
        canvas.drawRoundRect(64f, 64f, 576f, 296f, 24f, 24f, cardPaint)
        val textPaint = Paint().apply {
            color = 0xFF0B7285.toInt()
            textSize = 36f
            isAntiAlias = true
            isFakeBoldText = true
        }
        canvas.drawText("Alkemio Clarity", 104f, 165f, textPaint)
        val subPaint = Paint().apply {
            color = 0xFF5C6670.toInt()
            textSize = 22f
            isAntiAlias = true
        }
        canvas.drawText("Android Jetpack Compose · 4 · 8 · 16", 104f, 215f, subPaint)
        FileOutputStream(file).use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return file.absolutePath
    }

    private fun captureScene(
        scene: String,
        appearance: FfiAppearancePreference,
        widthDp: Int,
        filename: String,
    ) {
        val sampleImg = createSamplePreviewPng()
        val store = AlkemioStore(
            dataDir = tempFolder.root.absolutePath,
            secureStore = object : FfiSecureStore {
                override fun get(key: String): String? = null
                override fun set(key: String, value: String) {}
                override fun delete(key: String) {}
                override fun writerScopeId(): String = "visual-qa"
            },
            oauthAuthorizer = object : OAuthAuthorizer {
                override suspend fun authorize(
                    authorizeUrl: String,
                    expectedRedirectUri: String,
                    expectedState: String,
                ): OAuthCallbackPayload = throw OAuthError.Cancelled()

                override fun cancelActiveSession() {}
            },
            localPrefs = InMemoryLocalPreferencesStore(),
            demoScene = scene,
            demoAppearance = appearance,
            demoImagePath = sampleImg,
        )

        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = widthDp)
        }
        composeRule.waitForIdle()

        var rendered: Bitmap? = null
        composeRule.runOnUiThread {
            val view = composeRule.activity.window.decorView
            val w = view.width.coerceAtLeast(1)
            val h = view.height.coerceAtLeast(1)
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)
            view.draw(canvas)
            // Composite any active ModalBottomSheet / Dialog window on top of the activity decorView
            val dialog = ShadowDialog.getLatestDialog()
            if (dialog != null && dialog.isShowing) {
                val dialogView = dialog.window?.decorView
                if (dialogView != null && dialogView.width > 0 && dialogView.height > 0) {
                    val save = canvas.save()
                    val topOffset = (h - dialogView.height).coerceAtLeast(0).toFloat()
                    canvas.translate(0f, topOffset)
                    dialogView.draw(canvas)
                    canvas.restoreToCount(save)
                }
            }
            rendered = bmp
        }

        val bitmap = requireNotNull(rendered) { "Failed to render view bitmap" }
        assertTrue("Rendered bitmap must be non-empty", bitmap.width > 0 && bitmap.height > 0)
        val outFile = File(outDir(), filename)
        FileOutputStream(outFile).use { fos ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)
        }
        assertTrue("Screenshot must exist: ${outFile.absolutePath}", outFile.exists() && outFile.length() > 1024L)
    }

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneChatsLight() = captureScene("phone-chats", FfiAppearancePreference.LIGHT, 393, "phone-chats-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneChatsDark() = captureScene("phone-chats", FfiAppearancePreference.DARK, 393, "phone-chats-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneTimelineTopLight() = captureScene("phone-timeline-top", FfiAppearancePreference.LIGHT, 393, "phone-timeline-top-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneTimelineTopDark() = captureScene("phone-timeline-top", FfiAppearancePreference.DARK, 393, "phone-timeline-top-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneTimelineLight() = captureScene("phone-timeline", FfiAppearancePreference.LIGHT, 393, "phone-timeline-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneTimelineDark() = captureScene("phone-timeline", FfiAppearancePreference.DARK, 393, "phone-timeline-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneLongPressLight() = captureScene("phone-longpress", FfiAppearancePreference.LIGHT, 393, "phone-longpress-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneLongPressDark() = captureScene("phone-longpress", FfiAppearancePreference.DARK, 393, "phone-longpress-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityLight() = captureScene("phone-activity", FfiAppearancePreference.LIGHT, 393, "phone-activity-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityDark() = captureScene("phone-activity", FfiAppearancePreference.DARK, 393, "phone-activity-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSettingsLight() = captureScene("phone-settings", FfiAppearancePreference.LIGHT, 393, "phone-settings-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSettingsDark() = captureScene("phone-settings", FfiAppearancePreference.DARK, 393, "phone-settings-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneLightboxDark() = captureScene("phone-lightbox", FfiAppearancePreference.DARK, 393, "phone-lightbox-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWideLight() = captureScene("tablet-wide", FfiAppearancePreference.LIGHT, 1280, "tablet-wide-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWideDark() = captureScene("tablet-wide", FfiAppearancePreference.DARK, 1280, "tablet-wide-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallStageGridDark() = captureScene("call-stage-grid", FfiAppearancePreference.DARK, 393, "call-stage-grid-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallStageShareDark() = captureScene("call-stage-share", FfiAppearancePreference.DARK, 393, "call-stage-share-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureCallStageShareTabletDark() = captureScene("call-stage-share", FfiAppearancePreference.DARK, 1280, "call-stage-share-tablet-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureCallStageShareChatTabletDark() = captureScene("call-stage-share-chat", FfiAppearancePreference.DARK, 1280, "call-stage-share-chat-tablet-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallStagePhoneChatDark() = captureScene("call-stage-phone-chat", FfiAppearancePreference.DARK, 393, "call-stage-phone-chat-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallMinimizedLight() = captureScene("call-minimized", FfiAppearancePreference.LIGHT, 393, "call-minimized-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallMinimizedDark() = captureScene("call-minimized", FfiAppearancePreference.DARK, 393, "call-minimized-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallIncomingLight() = captureScene("call-incoming", FfiAppearancePreference.LIGHT, 393, "call-incoming-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun captureCallIncomingDark() = captureScene("call-incoming", FfiAppearancePreference.DARK, 393, "call-incoming-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneMemoLight() = captureScene("phone-memo", FfiAppearancePreference.LIGHT, 393, "phone-memo-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneMemoDark() = captureScene("phone-memo", FfiAppearancePreference.DARK, 393, "phone-memo-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletMemoLight() = captureScene("tablet-memo", FfiAppearancePreference.LIGHT, 1280, "tablet-memo-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletMemoDark() = captureScene("tablet-memo", FfiAppearancePreference.DARK, 1280, "tablet-memo-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityEmptyLight() = captureScene("tablet-activity-empty", FfiAppearancePreference.LIGHT, 1280, "tablet-activity-empty-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityEmptyDark() = captureScene("tablet-activity-empty", FfiAppearancePreference.DARK, 1280, "tablet-activity-empty-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityDetailMemoLight() = captureScene("tablet-activity-detail-memo", FfiAppearancePreference.LIGHT, 1280, "tablet-activity-detail-memo-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityDetailMemoDark() = captureScene("tablet-activity-detail-memo", FfiAppearancePreference.DARK, 1280, "tablet-activity-detail-memo-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityDetailSpaceLight() = captureScene("phone-activity-detail-space", FfiAppearancePreference.LIGHT, 393, "phone-activity-detail-space-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityDetailSpaceDark() = captureScene("phone-activity-detail-space", FfiAppearancePreference.DARK, 393, "phone-activity-detail-space-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWhiteboardViewerLight() = captureScene("tablet-whiteboard-viewer", FfiAppearancePreference.LIGHT, 1280, "tablet-whiteboard-viewer-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWhiteboardViewerDark() = captureScene("tablet-whiteboard-viewer", FfiAppearancePreference.DARK, 1280, "tablet-whiteboard-viewer-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWhiteboardViewerLight() = captureScene("phone-whiteboard-viewer", FfiAppearancePreference.LIGHT, 393, "phone-whiteboard-viewer-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWhiteboardViewerDark() = captureScene("phone-whiteboard-viewer", FfiAppearancePreference.DARK, 393, "phone-whiteboard-viewer-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWhiteboardEditLight() = captureScene("tablet-whiteboard-edit", FfiAppearancePreference.LIGHT, 1280, "tablet-whiteboard-edit-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWhiteboardEditDark() = captureScene("tablet-whiteboard-edit", FfiAppearancePreference.DARK, 1280, "tablet-whiteboard-edit-dark.png")

    // WP-M7-1b: Spaces Lens, Outline, Review Mode + Comments, Actionable Activity Briefing & Collabora WOPI

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpacesSwitcherLight() = captureScene("phone-spaces-switcher", FfiAppearancePreference.LIGHT, 393, "phone-spaces-switcher-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpacesSwitcherDark() = captureScene("phone-spaces-switcher", FfiAppearancePreference.DARK, 393, "phone-spaces-switcher-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpacesSwitcherLight() = captureScene("tablet-spaces-switcher", FfiAppearancePreference.LIGHT, 1280, "tablet-spaces-switcher-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceLensLight() = captureScene("phone-space-lens", FfiAppearancePreference.LIGHT, 393, "phone-space-lens-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceLensDark() = captureScene("phone-space-lens", FfiAppearancePreference.DARK, 393, "phone-space-lens-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceLensLight() = captureScene("tablet-space-lens", FfiAppearancePreference.LIGHT, 1280, "tablet-space-lens-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceLensDark() = captureScene("tablet-space-lens", FfiAppearancePreference.DARK, 1280, "tablet-space-lens-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpacePollSelectedLight() = captureScene("phone-space-poll-selected", FfiAppearancePreference.LIGHT, 393, "phone-space-poll-selected-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpacePollSelectedDark() = captureScene("tablet-space-poll-selected", FfiAppearancePreference.DARK, 1280, "tablet-space-poll-selected-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceOutlineLight() = captureScene("phone-space-outline", FfiAppearancePreference.LIGHT, 393, "phone-space-outline-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceOutlineDark() = captureScene("tablet-space-outline", FfiAppearancePreference.DARK, 1280, "tablet-space-outline-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceReviewCommentsLight() = captureScene("phone-space-review-comments", FfiAppearancePreference.LIGHT, 393, "phone-space-review-comments-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceReviewCommentsPeekLight() = captureScene("phone-space-review-comments-peek", FfiAppearancePreference.LIGHT, 393, "phone-space-review-comments-peek-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceReviewCommentsDark() = captureScene("phone-space-review-comments", FfiAppearancePreference.DARK, 393, "phone-space-review-comments-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceReviewCommentsFullDark() = captureScene("phone-space-review-comments-full", FfiAppearancePreference.DARK, 393, "phone-space-review-comments-full-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceReviewCommentsDark() = captureScene("tablet-space-review-comments", FfiAppearancePreference.DARK, 1280, "tablet-space-review-comments-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityBriefingLight() = captureScene("phone-activity-briefing", FfiAppearancePreference.LIGHT, 393, "phone-activity-briefing-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityBriefingDark() = captureScene("phone-activity-briefing", FfiAppearancePreference.DARK, 393, "phone-activity-briefing-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityBriefingLight() = captureScene("tablet-activity-briefing", FfiAppearancePreference.LIGHT, 1280, "tablet-activity-briefing-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityBriefingDark() = captureScene("tablet-activity-briefing", FfiAppearancePreference.DARK, 1280, "tablet-activity-briefing-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWopiOfficeLight() = captureScene("phone-wopi-office", FfiAppearancePreference.LIGHT, 393, "phone-wopi-office-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWopiOfficeDiscussionLight() = captureScene("phone-wopi-office-discussion", FfiAppearancePreference.LIGHT, 393, "phone-wopi-office-discussion-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWopiOfficeDiscussionDark() = captureScene("phone-wopi-office-discussion", FfiAppearancePreference.DARK, 393, "phone-wopi-office-discussion-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneWopiViewOnlyLight() = captureScene("phone-wopi-view-only", FfiAppearancePreference.LIGHT, 393, "phone-wopi-view-only-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWopiViewOnlyDark() = captureScene("tablet-wopi-view-only", FfiAppearancePreference.DARK, 1280, "tablet-wopi-view-only-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletWopiOfficeDark() = captureScene("tablet-wopi-office", FfiAppearancePreference.DARK, 1280, "tablet-wopi-office-dark.png")

    // WP-M7-1c: Native In-App PDF Viewer + Attached Discussion, Activity Collabora & PDF cards, Clickable Comment Links

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhonePdfViewerLight() = captureScene("phone-pdf-viewer", FfiAppearancePreference.LIGHT, 393, "phone-pdf-viewer-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhonePdfViewerDiscussionDark() = captureScene("phone-pdf-viewer-discussion", FfiAppearancePreference.DARK, 393, "phone-pdf-viewer-discussion-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletPdfViewerLight() = captureScene("tablet-pdf-viewer", FfiAppearancePreference.LIGHT, 1280, "tablet-pdf-viewer-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletPdfViewerDark() = captureScene("tablet-pdf-viewer", FfiAppearancePreference.DARK, 1280, "tablet-pdf-viewer-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityDocsLight() = captureScene("phone-activity-docs", FfiAppearancePreference.LIGHT, 393, "phone-activity-docs-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityDocsDark() = captureScene("tablet-activity-docs", FfiAppearancePreference.DARK, 1280, "tablet-activity-docs-dark.png")
}
