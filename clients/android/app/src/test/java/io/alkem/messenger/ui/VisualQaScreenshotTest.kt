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
import io.alkem.messenger.ui.collab.PdfRenderPolicy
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
        PdfRenderPolicy.testFallbackRenderer = { path, pageIndex ->
            renderA4PdfPageBitmapForHostJvm(path, pageIndex)
        }
    }

    @After
    fun restoreProductionAsyncDecodePolicy() {
        LocalImageDecodePolicy.allowSynchronousDecodeForTests = false
        PdfRenderPolicy.testFallbackRenderer = null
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

    /**
     * Writes a genuine valid 2-page A4 PDF 1.4 file (595×842 pt) to [tempFolder] without
     * relying on Robolectric's unimplemented `PdfDocument` shadow.
     */
    private fun createSampleTwoPagePdf(): String {
        val file = File(tempFolder.root, "climate-lab-charter-2026.pdf")
        val objects = listOf(
            "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
            "2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>\nendobj\n",
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 5 0 R /Resources << /Font << /F1 7 0 R >> >> >>\nendobj\n",
            "4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 6 0 R /Resources << /Font << /F1 7 0 R >> >> >>\nendobj\n",
            "5 0 obj\n<< /Length 74 >>\nstream\nBT /F1 18 Tf 50 760 Td (Climate Lab Charter 2026 - Page 1 of 2) Tj ET\nendstream\nendobj\n",
            "6 0 obj\n<< /Length 74 >>\nstream\nBT /F1 18 Tf 50 760 Td (Climate Lab Charter 2026 - Page 2 of 2) Tj ET\nendstream\nendobj\n",
            "7 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
        )
        val sb = StringBuilder("%PDF-1.4\n")
        val offsets = mutableListOf(0)
        for (obj in objects) {
            offsets.add(sb.length)
            sb.append(obj)
        }
        val xrefPos = sb.length
        sb.append("xref\n0 ${objects.size + 1}\n")
        sb.append("0000000000 65535 f \n")
        for (i in 1 until offsets.size) {
            sb.append(String.format("%010d 00000 n \n", offsets[i]))
        }
        sb.append("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R >>\nstartxref\n$xrefPos\n%%EOF\n")
        file.writeText(sb.toString(), Charsets.US_ASCII)
        return file.absolutePath
    }

    /**
     * Renders a crisp white-paper A4 page [Bitmap] for headless Robolectric tests when host
     * JVM lacks Android's native `libpdfium.so`, reading the real page count from the PDF file.
     */
    private fun renderA4PdfPageBitmapForHostJvm(path: String, pageIndex: Int): Pair<Int, Bitmap>? {
        val file = File(path)
        if (!file.isFile) return null
        val raw = runCatching { file.readText(Charsets.US_ASCII) }.getOrNull() ?: return null
        val countMatch = Regex("""/Count\s+(\d+)""").find(raw)
        val totalPages = countMatch?.groupValues?.getOrNull(1)?.toIntOrNull()?.coerceAtLeast(1) ?: 2
        val pageNum = (pageIndex + 1).coerceIn(1, totalPages)

        val w = 1190
        val h = 1684
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        c.drawColor(0xFFFFFFFF.toInt())

        val headerBg = Paint().apply { color = 0xFF0B7285.toInt() }
        c.drawRect(0f, 0f, w.toFloat(), 184f, headerBg)

        val headerTitle = Paint().apply {
            color = 0xFFFFFFFF.toInt()
            textSize = 46f
            isAntiAlias = true
            isFakeBoldText = true
        }
        c.drawText("Climate Lab Charter 2026", 88f, 102f, headerTitle)
        val headerSub = Paint().apply {
            color = 0xFFD9F2F7.toInt()
            textSize = 24f
            isAntiAlias = true
        }
        c.drawText("European Cities Hub  ·  Official PDF  ·  Page $pageNum of $totalPages", 88f, 146f, headerSub)

        val h2 = Paint().apply {
            color = 0xFF1A1D21.toInt()
            textSize = 36f
            isAntiAlias = true
            isFakeBoldText = true
        }
        val body = Paint().apply {
            color = 0xFF3A434D.toInt()
            textSize = 27f
            isAntiAlias = true
        }
        val rule = Paint().apply {
            color = 0xFFDDE3E9.toInt()
            strokeWidth = 3f
        }

        c.drawText("1. Municipal Decarbonisation Milestones", 88f, 292f, h2)
        c.drawLine(88f, 320f, 1102f, 320f, rule)
        c.drawText("Partner cities commit to transparent quarterly open energy telemetry,", 88f, 386f, body)
        c.drawText("shared electric bus depot procurement standards, and open community", 88f, 430f, body)
        c.drawText("impact reporting across all participating municipal transit corridors.", 88f, 474f, body)

        val boxPaint = Paint().apply { color = 0xFFF3F7F9.toInt() }
        c.drawRoundRect(88f, 540f, 1102f, 824f, 18f, 18f, boxPaint)
        val accentBar = Paint().apply { color = 0xFF0B7285.toInt() }
        c.drawRect(88f, 540f, 100f, 824f, accentBar)
        c.drawText("Key Q2 Deliverables", 132f, 608f, h2)
        c.drawText("• 34% peak-load reduction across 18 articulated transit routes", 132f, 668f, body)
        c.drawText("• Open telemetry data schema published under EUPL-1.2", 132f, 720f, body)
        c.drawText("• Joint municipal co-financing review completed in Stage 2", 132f, 772f, body)

        val footer = Paint().apply {
            color = 0xFF5C6670.toInt()
            textSize = 22f
            isAntiAlias = true
        }
        c.drawLine(88f, 1560f, 1102f, 1560f, rule)
        c.drawText("Alkemio · Climate Lab", 88f, 1612f, footer)
        c.drawText("Page $pageNum of $totalPages", 960f, 1612f, footer)

        return totalPages to bmp
    }

    private fun captureScene(
        scene: String,
        appearance: FfiAppearancePreference,
        widthDp: Int,
        filename: String,
    ) {
        val sampleImg = createSamplePreviewPng()
        val samplePdf = if (scene.contains("pdf-viewer")) createSampleTwoPagePdf() else null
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
            demoPdfPath = samplePdf,
        )

        composeRule.setContent {
            AdaptiveMessengerShell(store = store, overrideWidthDp = widthDp)
        }
        composeRule.waitForIdle()
        if (samplePdf != null) {
            // Allow IO PdfRenderer open + page render coroutines to post bitmap back to main thread
            val deadline = System.currentTimeMillis() + 400L
            while (System.currentTimeMillis() < deadline) {
                composeRule.waitForIdle()
                Thread.sleep(20L)
            }
            composeRule.waitForIdle()
        }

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

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityDetailOfficeLight() = captureScene("phone-activity-detail-office", FfiAppearancePreference.LIGHT, 393, "phone-activity-detail-office-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityDocsOfficeDark() = captureScene("tablet-activity-docs-office", FfiAppearancePreference.DARK, 1280, "tablet-activity-docs-office-dark.png")
}
