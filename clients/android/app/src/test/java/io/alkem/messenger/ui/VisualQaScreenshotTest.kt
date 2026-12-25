package io.alkem.messenger.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performScrollToKey
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.InMemoryLocalPreferencesStore
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthCallbackPayload
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.ui.collab.PdfRenderPolicy
import io.alkem.messenger.ui.shell.AdaptiveMessengerShell
import io.alkem.messenger.ui.timeline.LocalImageDecodePolicy
import org.junit.After
import org.junit.Assert.assertEquals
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
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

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

    private val pdftoppmRenderCount = AtomicInteger(0)

    @Before
    fun enableSynchronousDecodeForScreenshots() {
        pdftoppmRenderCount.set(0)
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
     * Writes a genuine valid 2-page A4 PDF 1.4 file (595×842 pt) with real vector graphics
     * and Type1 Helvetica/Helvetica-Bold content streams to [tempFolder], rasterized via
     * Poppler `pdftoppm` on the host JVM for Visual QA screenshots.
     */
    private fun createSampleTwoPagePdf(): String {
        val file = File(tempFolder.root, "climate-lab-charter-2026.pdf")
        val page1Stream = buildString {
            // White page background
            append("1 1 1 rg 0 0 595 842 re f\n")
            // Teal header banner (top of A4: y = 748..842)
            append("0.043 0.447 0.522 rg 0 748 595 94 re f\n")
            // Header Title & Subtitle
            append("1 1 1 rg BT /F2 22 Tf 44 794 Td (Climate Lab Charter 2026) Tj ET\n")
            append("0.851 0.949 0.969 rg BT /F1 11.5 Tf 44 770 Td (European Cities Hub  -  Official PDF  -  Page 1 of 2) Tj ET\n")
            // Section 1 heading + hairline divider
            append("0.102 0.114 0.129 rg BT /F2 17 Tf 44 696 Td (1. Municipal Decarbonisation Milestones) Tj ET\n")
            append("0.867 0.890 0.914 RG 1 w 44 684 m 551 684 l S\n")
            // Executive summary paragraph
            append("0.227 0.263 0.302 rg BT /F1 12.5 Tf 44 652 Td (Partner cities commit to transparent quarterly open energy telemetry,) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12.5 Tf 44 632 Td (shared electric bus depot procurement standards, and open community) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12.5 Tf 44 612 Td (impact reporting across all participating municipal transit corridors.) Tj ET\n")
            // Shaded callout box + teal accent bar (y = 438..582)
            append("0.953 0.969 0.976 rg 44 438 507 144 re f\n")
            append("0.043 0.447 0.522 rg 44 438 6 144 re f\n")
            append("0.102 0.114 0.129 rg BT /F2 15 Tf 66 550 Td (Key Q2 Deliverables) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12 Tf 66 520 Td (- 34% peak-load reduction across 18 articulated transit routes) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12 Tf 66 494 Td (- Open telemetry data schema published under EUPL-1.2) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12 Tf 66 468 Td (- Joint municipal co-financing review completed in Stage 2) Tj ET\n")
            // Section 2 preview
            append("0.102 0.114 0.129 rg BT /F2 15 Tf 44 386 Td (2. Shared Technical Annexes) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12 Tf 44 358 Td (Depot grid-interconnect schedules and telemetry schemas are maintained) Tj ET\n")
            append("0.227 0.263 0.302 rg BT /F1 12 Tf 44 338 Td (in the Climate Lab Space with attached Discussion threads for review.) Tj ET\n")
            // Footer divider + labels
            append("0.867 0.890 0.914 RG 1 w 44 62 m 551 62 l S\n")
            append("0.361 0.400 0.439 rg BT /F1 10.5 Tf 44 40 Td (Alkemio  -  Climate Lab) Tj ET\n")
            append("0.361 0.400 0.439 rg BT /F1 10.5 Tf 492 40 Td (Page 1 of 2) Tj ET\n")
        }
        val page2Stream = buildString {
            append("1 1 1 rg 0 0 595 842 re f\n")
            append("0.043 0.447 0.522 rg 0 748 595 94 re f\n")
            append("1 1 1 rg BT /F2 22 Tf 44 794 Td (Climate Lab Charter 2026) Tj ET\n")
            append("0.851 0.949 0.969 rg BT /F1 11.5 Tf 44 770 Td (European Cities Hub  -  Official PDF  -  Page 2 of 2) Tj ET\n")
            append("0.102 0.114 0.129 rg BT /F2 17 Tf 44 696 Td (3. Governance & Sign-Off Schedule) Tj ET\n")
            append("0.867 0.890 0.914 RG 1 w 44 684 m 551 684 l S\n")
            append("0.227 0.263 0.302 rg BT /F1 12.5 Tf 44 652 Td (Working group leads ratify technical annexes during Thursday's review.) Tj ET\n")
            append("0.867 0.890 0.914 RG 1 w 44 62 m 551 62 l S\n")
            append("0.361 0.400 0.439 rg BT /F1 10.5 Tf 44 40 Td (Alkemio  -  Climate Lab) Tj ET\n")
            append("0.361 0.400 0.439 rg BT /F1 10.5 Tf 492 40 Td (Page 2 of 2) Tj ET\n")
        }
        val objects = listOf(
            "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
            "2 0 obj\n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>\nendobj\n",
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 5 0 R /Resources << /Font << /F1 7 0 R /F2 8 0 R >> >> >>\nendobj\n",
            "4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 6 0 R /Resources << /Font << /F1 7 0 R /F2 8 0 R >> >> >>\nendobj\n",
            "5 0 obj\n<< /Length ${page1Stream.toByteArray(Charsets.US_ASCII).size} >>\nstream\n${page1Stream}endstream\nendobj\n",
            "6 0 obj\n<< /Length ${page2Stream.toByteArray(Charsets.US_ASCII).size} >>\nstream\n${page2Stream}endstream\nendobj\n",
            "7 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
            "8 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>\nendobj\n",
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
     * Genuinely rasterizes the actual `.pdf` bytes on the host JVM using Poppler `pdftoppm`
     * so Visual QA screenshots verify real PDF content rendering through `PdfDocumentScreen`'s
     * `Image(bitmap = ...)` viewer path.
     */
    private fun renderA4PdfPageBitmapForHostJvm(path: String, pageIndex: Int): Pair<Int, Bitmap>? {
        val file = File(path)
        if (!file.isFile) return null
        val raw = runCatching { file.readText(Charsets.US_ASCII) }.getOrNull() ?: return null
        val countMatch = Regex("""/Count\s+(\d+)""").find(raw)
        val totalPages = countMatch?.groupValues?.getOrNull(1)?.toIntOrNull()?.coerceAtLeast(1) ?: 2
        val pageNum = (pageIndex + 1).coerceIn(1, totalPages)

        val outPrefix = File(tempFolder.root, "pdftoppm-page-$pageNum-${System.nanoTime()}").absolutePath
        val proc = ProcessBuilder(
            "pdftoppm",
            "-png",
            "-r",
            "144",
            "-f",
            pageNum.toString(),
            "-l",
            pageNum.toString(),
            "-singlefile",
            "--",
            file.absolutePath,
            outPrefix,
        ).redirectErrorStream(true).start()
        val finished = proc.waitFor(15, TimeUnit.SECONDS)
        if (!finished) {
            proc.destroyForcibly()
            return null
        }
        if (proc.exitValue() != 0) return null
        val pngFile = File("$outPrefix.png")
        if (!pngFile.isFile || pngFile.length() <= 0L) return null
        val bmp = BitmapFactory.decodeFile(pngFile.absolutePath) ?: return null
        pdftoppmRenderCount.incrementAndGet()
        return totalPages to bmp
    }

    private fun captureScene(
        scene: String,
        appearance: FfiAppearancePreference,
        widthDp: Int,
        filename: String,
        afterCompose: (() -> Unit)? = null,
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
        if (afterCompose != null) {
            afterCompose()
            composeRule.waitForIdle()
        }
        if (samplePdf != null) {
            // Allow IO PdfRenderer/pdftoppm open + page render coroutines to post bitmap back to main thread
            val deadline = System.currentTimeMillis() + 5_000L
            while (System.currentTimeMillis() < deadline && pdftoppmRenderCount.get() == 0) {
                composeRule.waitForIdle()
                Thread.sleep(20L)
            }
            composeRule.waitForIdle()
            assertTrue("Expected pdftoppm to rasterize at least 1 real PDF page", pdftoppmRenderCount.get() >= 1)
            assertEquals("Page 0 must be rendered strictly once on initial mount (zero double-render)", 1, pdftoppmRenderCount.get())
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
    fun captureTabletSpaceReviewCommentsLight() = captureScene("tablet-space-review-comments", FfiAppearancePreference.LIGHT, 1280, "tablet-space-review-comments-light.png")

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

    // WP-M7-1d: Grouped Activity Reply Cards, Tablet Docked Memo Split View & Upgraded WCAG Section Headers

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityGroupedLight() = captureScene("phone-activity-grouped", FfiAppearancePreference.LIGHT, 393, "phone-activity-grouped-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityGroupedDark() = captureScene("phone-activity-grouped", FfiAppearancePreference.DARK, 393, "phone-activity-grouped-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityGroupedExpandedLight() = captureScene("phone-activity-grouped-expanded", FfiAppearancePreference.LIGHT, 393, "phone-activity-grouped-expanded-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityGroupedExpandedDark() = captureScene("phone-activity-grouped-expanded", FfiAppearancePreference.DARK, 393, "phone-activity-grouped-expanded-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivitySectionsScrolledLight() = captureScene(
        scene = "phone-activity-grouped",
        appearance = FfiAppearancePreference.LIGHT,
        widthDp = 393,
        filename = "phone-activity-sections-scrolled-light.png",
        afterCompose = {
            composeRule.onNodeWithTag("activity_feed_list").performScrollToKey("section-moved")
        },
    )

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivitySectionsScrolledDark() = captureScene(
        scene = "phone-activity-grouped",
        appearance = FfiAppearancePreference.DARK,
        widthDp = 393,
        filename = "phone-activity-sections-scrolled-dark.png",
        afterCompose = {
            composeRule.onNodeWithTag("activity_feed_list").performScrollToKey("section-moved")
        },
    )

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneActivityEarlierLight() = captureScene("phone-activity-earlier", FfiAppearancePreference.LIGHT, 393, "phone-activity-earlier-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityGroupedLight() = captureScene("tablet-activity-grouped", FfiAppearancePreference.LIGHT, 1280, "tablet-activity-grouped-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletActivityGroupedDark() = captureScene("tablet-activity-grouped", FfiAppearancePreference.DARK, 1280, "tablet-activity-grouped-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceDockedMemoLight() = captureScene("tablet-space-docked-memo", FfiAppearancePreference.LIGHT, 1280, "tablet-space-docked-memo-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceDockedMemoDark() = captureScene("tablet-space-docked-memo", FfiAppearancePreference.DARK, 1280, "tablet-space-docked-memo-dark.png")

    // WP-M7-2b: Composer + Draft/Error states, Post Reactions & Watch, Scoped Search, Space Application Form & Platform Forum

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceComposerLight() = captureScene("phone-space-composer", FfiAppearancePreference.LIGHT, 393, "phone-space-composer-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceComposerDark() = captureScene("tablet-space-composer", FfiAppearancePreference.DARK, 1280, "tablet-space-composer-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceDraftsLight() = captureScene("phone-space-drafts", FfiAppearancePreference.LIGHT, 393, "phone-space-drafts-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpacePostReactionsLight() = captureScene("phone-space-post-reactions", FfiAppearancePreference.LIGHT, 393, "phone-space-post-reactions-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpacePostReactionsDark() = captureScene("tablet-space-post-reactions", FfiAppearancePreference.DARK, 1280, "tablet-space-post-reactions-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceSearchLight() = captureScene("phone-space-search", FfiAppearancePreference.LIGHT, 393, "phone-space-search-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceSearchDark() = captureScene("tablet-space-search", FfiAppearancePreference.DARK, 1280, "tablet-space-search-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneSpaceApplyLight() = captureScene("phone-space-apply", FfiAppearancePreference.LIGHT, 393, "phone-space-apply-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletSpaceApplyDark() = captureScene("tablet-space-apply", FfiAppearancePreference.DARK, 1280, "tablet-space-apply-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneForumLight() = captureScene("phone-forum", FfiAppearancePreference.LIGHT, 393, "phone-forum-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w393dp-h852dp-xxhdpi")
    fun capturePhoneForumDark() = captureScene("phone-forum", FfiAppearancePreference.DARK, 393, "phone-forum-dark.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletForumLight() = captureScene("tablet-forum", FfiAppearancePreference.LIGHT, 1280, "tablet-forum-light.png")

    @Test
    @Config(sdk = [34], qualifiers = "w1280dp-h800dp-xhdpi")
    fun captureTabletForumDark() = captureScene("tablet-forum", FfiAppearancePreference.DARK, 1280, "tablet-forum-dark.png")
}
