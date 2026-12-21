package io.alkem.messenger.ui.collab

import io.alkem.messenger.design.ClarityStrings
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.alkemio_ffi.BoardRect
import java.io.File
import kotlin.math.PI

class WhiteboardAkdlAndCameraTest {

    private fun resolveFixture(name: String): File {
        val candidates = listOf(
            File("../../../crates/alkemio-collab/tests/fixtures/$name"),
            File("../../crates/alkemio-collab/tests/fixtures/$name"),
            File("crates/alkemio-collab/tests/fixtures/$name"),
        )
        return candidates.firstOrNull { it.isFile }
            ?: error("Could not locate AKDL golden fixture $name from ${File(".").absolutePath}")
    }

    @Test
    fun decodesAndRoundTripsGoldenAkdlV1FixtureByteForByte() {
        val goldenBytes = resolveFixture("akdl.v1").readBytes()
        val ops = AkdlDecoder.decode(goldenBytes)

        assertEquals(11, ops.size)
        assertEquals(AkdlOp.PathBegin(1), ops[0])
        assertEquals(AkdlOp.Move(0.0, 2.0), ops[1])
        assertEquals(AkdlOp.Line(2.0, 4.0), ops[2])
        assertEquals(AkdlOp.Quad(1.0, 2.0, 3.0, 4.0), ops[3])
        assertEquals(AkdlOp.Cubic(1.0, 2.0, 3.0, 4.0, 5.0, 6.0), ops[4])
        assertEquals(AkdlOp.Close, ops[5])
        assertEquals(AkdlOp.Fill(AkdlDecoder.rgbaToArgb(1, 2, 3, 255)), ops[6])
        assertEquals(
            AkdlOp.Stroke(
                argb = AkdlDecoder.rgbaToArgb(4, 5, 6, 200),
                width = 2.0,
                cap = 1,
                join = 2,
                dashes = doubleArrayOf(3.0, 5.0),
                phase = 1.0,
            ),
            ops[7],
        )
        assertEquals(
            AkdlOp.TextLine(
                fontId = 2,
                size = 12.0,
                argb = AkdlDecoder.rgbaToArgb(8, 10, 12, 255),
                x = 2.0,
                baseline = 9.0,
                width = 80.0,
                align = 1,
                text = "Hi ☕",
            ),
            ops[8],
        )
        assertEquals(
            AkdlOp.Image(
                fileId = "fixture",
                dst = AkdlRect(0.0, 0.0, 50.0, 40.0),
                crop = AkdlRect(0.25, 0.0, 0.5, 1.0),
                flipFlags = 2,
            ),
            ops[9],
        )
        assertEquals(
            AkdlOp.Placeholder(
                kind = 2,
                rect = AkdlRect(1.0, 2.0, 3.0, 4.0),
                label = "Embed",
            ),
            ops[10],
        )

        assertArrayEquals(goldenBytes, AkdlEncoder.encode(ops))
    }

    @Test
    fun decodesAndRoundTripsGoldenAkdlV2PatternFixtureByteForByte() {
        val goldenBytes = resolveFixture("akdl-pattern.v2").readBytes()
        val ops = AkdlDecoder.decode(goldenBytes)

        assertEquals(6, ops.size)
        assertEquals(AkdlOp.PathBegin(0), ops[0])
        assertEquals(AkdlOp.Move(1.0, 2.0), ops[1])
        assertEquals(AkdlOp.Line(21.0, 2.0), ops[2])
        assertEquals(AkdlOp.Line(1.0, 22.0), ops[3])
        assertEquals(AkdlOp.Close, ops[4])

        val tile = ops[5] as AkdlOp.TileFill
        assertEquals(AkdlDecoder.rgbaToArgb(12, 34, 56, 128), tile.argb)
        assertEquals(8.0, tile.size, 1e-9)
        assertEquals(PI / 4.0, tile.angleRad, 1e-9)
        assertEquals(1.0, tile.width, 1e-9)
        assertEquals(4.0, tile.edgeY, 1e-9)
        assertEquals(5.0, tile.middleY, 1e-9)
        assertTrue(tile.zigzag)

        assertArrayEquals(goldenBytes, AkdlEncoder.encode(ops))
    }

    @Test
    fun rejectsMalformedOrInvalidAkdlStreams() {
        val v1 = resolveFixture("akdl.v1").readBytes()
        val v2 = resolveFixture("akdl-pattern.v2").readBytes()

        fun assertFails(bytes: ByteArray) {
            val threw = runCatching { AkdlDecoder.decode(bytes) }.isFailure
            assertTrue("Expected AKDL decode failure", threw)
        }

        // Truncated stream
        assertFails(v1.copyOf(v1.size - 1))
        // Unknown version 3
        assertFails(byteArrayOf('A'.code.toByte(), 'K'.code.toByte(), 'D'.code.toByte(), 'L'.code.toByte(), 3, 0))
        // CLOSE without MOVE
        assertFails(byteArrayOf('A'.code.toByte(), 'K'.code.toByte(), 'D'.code.toByte(), 'L'.code.toByte(), 1, 0, 6))
        // TILE_FILL in v1 stream
        val wrongVersion = v2.copyOf().also { it[4] = 1 }
        assertFails(wrongVersion)
        // TILE_FILL with invalid size = 0.0
        val badTile = AkdlOp.TileFill(0xFF000000.toInt(), 0.0, 0.0, 1.0, 0.0, 0.0, false)
        assertFails(
            AkdlEncoder.encode(
                listOf(AkdlOp.PathBegin(0), AkdlOp.Move(0.0, 0.0), AkdlOp.Line(10.0, 0.0), badTile),
            ),
        )
        // Non-finite NaN coordinate
        assertFails(AkdlEncoder.encode(listOf(AkdlOp.PathBegin(0), AkdlOp.Move(Double.NaN, 0.0))))
        // Invalid cap variant
        assertFails(
            AkdlEncoder.encode(
                listOf(
                    AkdlOp.PathBegin(0),
                    AkdlOp.Move(0.0, 0.0),
                    AkdlOp.Stroke(0xFF000000.toInt(), 2.0, 9, 0, doubleArrayOf(), 0.0),
                ),
            ),
        )
        // Rect coordinate overflow (x + width == Infinity)
        assertFails(
            AkdlEncoder.encode(
                listOf(
                    AkdlOp.Placeholder(
                        kind = 2,
                        rect = AkdlRect(Double.MAX_VALUE, 0.0, Double.MAX_VALUE, 10.0),
                        label = "Overflow",
                    ),
                ),
            ),
        )
    }

    @Test
    fun cameraMathFitZoomPivotVisibilityAndFormattersWork() {
        val scene = BoardRect(100.0, 50.0, 800.0, 400.0)
        val fitted = BoardCameraState.fitRect(scene, viewportWidthPx = 1000f, viewportHeightPx = 600f, paddingPx = 50f)
        // Center of scene (500, 250) maps to center of viewport (500, 300)
        assertEquals(500f, fitted.sceneToScreenX(500.0), 0.5f)
        assertEquals(300f, fitted.sceneToScreenY(250.0), 0.5f)
        assertTrue(fitted.isContentVisible(scene, 1000f, 600f))

        // Zooming around an arbitrary pivot preserves the scene coordinate under that pivot
        val pivotX = 320f
        val pivotY = 210f
        val sceneBeforeX = fitted.screenToSceneX(pivotX.toDouble())
        val sceneBeforeY = fitted.screenToSceneY(pivotY.toDouble())
        val zoomed = fitted.zoomAround(2.0, pivotX, pivotY)
        assertEquals(sceneBeforeX, zoomed.screenToSceneX(pivotX.toDouble()), 1e-6)
        assertEquals(sceneBeforeY, zoomed.screenToSceneY(pivotY.toDouble()), 1e-6)

        // Panning far away detects off-screen content ("Scroll back to content")
        val pannedFar = fitted.panBy(5000f, 5000f)
        assertFalse(pannedFar.isContentVisible(scene, 1000f, 600f))

        // Timer formatting & color parsing
        assertEquals("02:45", formatBoardTimer(165u))
        assertEquals(ClarityStrings.boardTimerDone, formatBoardTimer(0u))
        assertEquals(0xFFF8F9FA.toInt(), parseBoardColor("#f8f9fa", 0))
        assertEquals(0x80112233.toInt(), parseBoardColor("#11223380", 0))
        assertEquals(0xFF00FF00.toInt(), parseBoardColor("#0f0", 0))
        assertEquals(0xFF123456.toInt(), parseBoardColor("transparent", 0xFF123456.toInt()))

        // WCAG contrast text color picker for collaborator pills
        assertEquals(0xFF141619.toInt(), bestContrastTextArgb(0xFFC77700.toInt())) // Amber -> dark ink (~5.1:1)
        assertEquals(0xFFFFFFFF.toInt(), bestContrastTextArgb(0xFF0B7285.toInt())) // Deep teal -> white ink (~5.5:1)
    }

    @Test
    fun imageDecodeCoordinatorSettlesWithoutInfiniteLoopWhenVisibleImagesExceedCache() {
        // 5 visible images (40 KiB each = 200 KiB total) inside a tiny 100 KiB cache
        val coordinator = BoardImageDecodeCoordinator<Int>(maxSizeKb = 100, sizeOfKb = { it })
        val visibleIds = listOf("img-1", "img-2", "img-3", "img-4", "img-5")
        val paths = visibleIds.associateWith { "/tmp/$it.png" }

        var totalDecodes = 0
        // Simulate 12 consecutive draw -> decode -> redraw passes on a stationary viewport
        for (pass in 0 until 12) {
            var anyQueued = false
            for (id in visibleIds) {
                if (coordinator.get(id) == null && coordinator.requestDecodeIfNeeded(id, paths.getValue(id))) {
                    anyQueued = true
                }
            }
            if (!anyQueued) break
            val batch = coordinator.drainPendingBatch()
            for (id in batch) {
                if (coordinator.shouldDecodeNow(id, paths.getValue(id))) {
                    totalDecodes += 1
                    coordinator.put(id, 40)
                }
            }
        }

        // Loop MUST settle in <= 5 decodes (at most 1 decode per visible image, zero infinite thrash)
        assertEquals(5, totalDecodes)
        // Subsequent redraws on the same stationary viewport queue 0 decodes
        assertFalse(visibleIds.any { coordinator.requestDecodeIfNeeded(it, paths.getValue(it)) })

        // Panning/zooming to a new viewport resets the eviction guard so evicted images re-decode on demand
        assertTrue(coordinator.resetEvictionGuard())
        assertTrue(coordinator.requestDecodeIfNeeded("img-1", paths.getValue("img-1")))

        // Single-bitmap byte budget downsampling caps decoded size <= cacheMaxBytes / 4
        val sample = computeBoardImageSampleSize(
            outWidth = 4096,
            outHeight = 4096,
            maxDimension = 2048,
            maxByteBudget = 1024L * 1024L, // 1 MiB budget -> 512x512x4 = 1 MiB -> sample = 8
        )
        assertEquals(8, sample)
    }

    @Test
    fun dpCameraConversionStatusPillAndStyleInspectorVisibilityMatchSpec() {
        // BoardCameraState.toFfiCamera(density) preserves exact world coordinate mapping in dp space
        val cam = BoardCameraState(offsetX = -200.0, offsetY = 120.0, zoom = 3.0)
        val density = 2.0f
        val ffiCam = cam.toFfiCamera(density)
        val px = 440.0
        val py = 260.0
        val worldLocalX = cam.screenToSceneX(px)
        val worldLocalY = cam.screenToSceneY(py)
        val worldFfiX = ffiCam.origin.x + (px / density) / ffiCam.zoom
        val worldFfiY = ffiCam.origin.y + (py / density) / ffiCam.zoom
        assertEquals(worldLocalX, worldFfiX, 1e-9)
        assertEquals(worldLocalY, worldFfiY, 1e-9)
        assertEquals(1.5, ffiCam.zoom, 1e-9)

        // Calm status pill matches MemoEditorScreen & client-web 1:1
        val liveSaved = uniffi.alkemio_ffi.CollabStatus(
            phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
            save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
            banner = null,
            users = 2u,
            editable = true,
            viewOnly = false,
            hasUnsavedEdits = false,
        )
        assertEquals(ClarityStrings.docStatusSaved, resolveBoardStatusPill(liveSaved, isEditable = true, closingBlocked = false).label)
        assertEquals(ClarityStrings.boardViewOnly, resolveBoardStatusPill(liveSaved, isEditable = false, closingBlocked = false).label)
        // Calm "Saved" parity with MemoEditorScreen: Live + SAVING/UNCONFIRMED stays calmly on "Saved"
        assertEquals(
            ClarityStrings.docStatusSaved,
            resolveBoardStatusPill(liveSaved.copy(save = uniffi.alkemio_ffi.CollabSaveState.SAVING), isEditable = true, closingBlocked = false).label,
        )
        assertEquals(
            ClarityStrings.docStatusSaved,
            resolveBoardStatusPill(liveSaved.copy(save = uniffi.alkemio_ffi.CollabSaveState.UNCONFIRMED), isEditable = true, closingBlocked = false).label,
        )
        // "Saving…" shows ONLY when DRAINING with unsaved edits
        assertEquals(
            ClarityStrings.docStatusSaving,
            resolveBoardStatusPill(
                liveSaved.copy(
                    phase = uniffi.alkemio_ffi.CollabPhase.DRAINING,
                    hasUnsavedEdits = true,
                    save = uniffi.alkemio_ffi.CollabSaveState.SAVING,
                ),
                isEditable = true,
                closingBlocked = false,
            ).label,
        )
        // CONNECTING / LOADING take priority over !isEditable so tablets never flash "View only" while connecting
        assertEquals(
            ClarityStrings.docStatusConnecting,
            resolveBoardStatusPill(
                liveSaved.copy(phase = uniffi.alkemio_ffi.CollabPhase.CONNECTING, editable = false, viewOnly = true),
                isEditable = false,
                closingBlocked = false,
            ).label,
        )
        assertEquals(
            ClarityStrings.docStatusSaveDelayed,
            resolveBoardStatusPill(liveSaved.copy(save = uniffi.alkemio_ffi.CollabSaveState.DELAYED), isEditable = true, closingBlocked = false).label,
        )
        assertEquals(
            ClarityStrings.docStatusOffline,
            resolveBoardStatusPill(liveSaved.copy(phase = uniffi.alkemio_ffi.CollabPhase.OFFLINE), isEditable = true, closingBlocked = false).label,
        )
        assertEquals(
            ClarityStrings.docStatusProblem,
            resolveBoardStatusPill(liveSaved, isEditable = true, closingBlocked = true).label,
        )

        // Contextual Style Inspector visibility
        val baseUi = uniffi.alkemio_ffi.BoardUiState(
            tool = uniffi.alkemio_ffi.BoardTool.SELECT,
            toolLocked = false,
            selectionCount = 0uL,
            locked = false,
            grouped = false,
            style = uniffi.alkemio_ffi.BoardStyleSummary(emptyStylePatch(), emptyList()),
            canUndo = false,
            canRedo = false,
            gridEnabled = false,
            snapEnabled = false,
            cursorKind = uniffi.alkemio_ffi.BoardCursorKind.DEFAULT,
        )
        assertFalse(shouldShowBoardStyleInspector(baseUi))
        assertFalse(shouldShowBoardStyleInspector(baseUi.copy(tool = uniffi.alkemio_ffi.BoardTool.HAND)))
        assertTrue(shouldShowBoardStyleInspector(baseUi.copy(selectionCount = 1uL)))
        assertTrue(shouldShowBoardStyleInspector(baseUi.copy(tool = uniffi.alkemio_ffi.BoardTool.RECTANGLE)))
        assertTrue(shouldShowBoardStyleInspector(baseUi.copy(tool = uniffi.alkemio_ffi.BoardTool.DRAW)))
    }

    @Test
    fun gestureStateMachineRejectsPenPalmEnforces150msPinchWindowAndCancelsExactlyOnce() {
        // 1. PEN stroke ignores resting TOUCH palm completely and finishes cleanly with UP
        val penSm = BoardGestureStateMachine()
        assertEquals(
            GestureDecision.EmitDown,
            penSm.onPrimaryDown(
                device = uniffi.alkemio_ffi.BoardPointerDevice.PEN,
                timestampMs = 1000L,
                isEditable = true,
                activeTool = uniffi.alkemio_ffi.BoardTool.DRAW,
                fingerDrawEnabled = true,
            ),
        )
        assertTrue(penSm.shouldIgnoreTouchPointers())
        assertEquals(GestureDecision.IgnoreSecondary, penSm.onSecondPointerDown(elapsedMs = 40L))
        assertEquals(GestureDecision.EmitUp, penSm.onAllPointersUp(aborted = false))
        assertEquals(GestureDecision.None, penSm.onCoroutineCancelled())

        // 2. TOUCH stroke + 2nd finger within 150ms emits exactly ONE CANCEL and transitions to local pinch/pan
        val pinchSm = BoardGestureStateMachine()
        assertEquals(
            GestureDecision.EmitDown,
            pinchSm.onPrimaryDown(
                device = uniffi.alkemio_ffi.BoardPointerDevice.TOUCH,
                timestampMs = 2000L,
                isEditable = true,
                activeTool = uniffi.alkemio_ffi.BoardTool.DRAW,
                fingerDrawEnabled = true,
            ),
        )
        assertEquals(GestureDecision.EmitCancelAndPan, pinchSm.onSecondPointerDown(elapsedMs = 80L))
        assertTrue(pinchSm.isLocalPanActive)
        assertFalse(pinchSm.isEditStrokeActive)
        assertEquals(GestureDecision.SyncCameraAfterPan, pinchSm.onAllPointersUp(aborted = false))
        assertEquals(GestureDecision.None, pinchSm.onCoroutineCancelled())

        // 3. TOUCH stroke + 2nd finger AFTER 150ms ignores secondary touch so deliberate stroke is not aborted
        val lateTouchSm = BoardGestureStateMachine()
        lateTouchSm.onPrimaryDown(
            device = uniffi.alkemio_ffi.BoardPointerDevice.TOUCH,
            timestampMs = 3000L,
            isEditable = true,
            activeTool = uniffi.alkemio_ffi.BoardTool.DRAW,
            fingerDrawEnabled = true,
        )
        assertEquals(GestureDecision.IgnoreSecondary, lateTouchSm.onSecondPointerDown(elapsedMs = 240L))
        assertTrue(lateTouchSm.isEditStrokeActive)
        // Aborted release (ACTION_CANCEL / consumed) emits CANCEL once; finally emits None
        assertEquals(GestureDecision.EmitCancel, lateTouchSm.onAllPointersUp(aborted = true))
        assertEquals(GestureDecision.None, lateTouchSm.onCoroutineCancelled())

        // 4. Coroutine cancellation mid-stroke emits CANCEL exactly once
        val cancelSm = BoardGestureStateMachine()
        cancelSm.onPrimaryDown(
            device = uniffi.alkemio_ffi.BoardPointerDevice.PEN,
            timestampMs = 4000L,
            isEditable = true,
            activeTool = uniffi.alkemio_ffi.BoardTool.RECTANGLE,
            fingerDrawEnabled = false,
        )
        assertEquals(GestureDecision.EmitCancel, cancelSm.onCoroutineCancelled())
        assertEquals(GestureDecision.None, cancelSm.onCoroutineCancelled())
    }

    @Test
    fun boardOverlayAccentUsesBoardLuminanceAndAll11BannersMapCleanly() {
        // Light board uses deep teal (#0B7285, 5.56:1 on white); dark board uses bright cyan (#2EC4DA)
        assertEquals(0xFF0B7285.toInt(), boardOverlayAccentArgb(0xFFF8F9FA.toInt()))
        assertEquals(0xFF0B7285.toInt(), boardOverlayAccentArgb(0xFFFFFFFF.toInt()))
        assertEquals(0xFF2EC4DA.toInt(), boardOverlayAccentArgb(0xFF1C1E22.toInt()))

        // All 11 CollabBanner variants map to non-blank ClarityStrings
        for (banner in uniffi.alkemio_ffi.CollabBanner.entries) {
            assertTrue(resolveBoardBannerText(banner).isNotBlank())
        }
        assertTrue(isBoardBannerDanger(uniffi.alkemio_ffi.CollabBanner.EDITS_NOT_SAVED))
        assertTrue(isBoardBannerDanger(uniffi.alkemio_ffi.CollabBanner.SIZE_LIMIT))
        assertTrue(isBoardBannerDanger(uniffi.alkemio_ffi.CollabBanner.DOCUMENT_DELETED))
        assertFalse(isBoardBannerDanger(uniffi.alkemio_ffi.CollabBanner.OFFLINE))
        assertFalse(isBoardBannerDanger(uniffi.alkemio_ffi.CollabBanner.JOURNAL_RESTORED))
    }
}
