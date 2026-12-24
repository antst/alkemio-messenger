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
    fun textEditControllerCommitsOnceAndNeverLeaksOldDraftIntoNewElement() {
        val controller = BoardTextEditController()
        val commits = mutableListOf<Pair<String, String>>()
        var cancels = 0

        val reqA = uniffi.alkemio_ffi.BoardTextEditRequest(
            elementId = "el-A",
            containerId = null,
            text = "Initial A",
            bounds = BoardRect(10.0, 20.0, 120.0, 32.0),
            angle = 0.0,
            fontFamily = 2u,
            fontSize = 18.0,
        )
        val reqB = reqA.copy(elementId = "el-B", text = "Initial B")

        // 1. Outside tap flushes A once; subsequent focus loss & onDispose produce ZERO extra commits
        val tokenA1 = controller.tokenFor(reqA)!!
        tokenA1.draft = "Edited A"
        assertTrue(controller.flushActive { id, text -> commits.add(id to text) })
        assertFalse(controller.commitOnce(tokenA1) { id, text -> commits.add(id to text) }) // focus loss
        assertFalse(controller.commitOnce(tokenA1) { id, text -> commits.add(id to text) }) // onDispose
        assertEquals(listOf("el-A" to "Edited A"), commits)

        // 2. Rust switches directly from A to B before A settles -> A's onDispose commits to el-A, NEVER el-B!
        commits.clear()
        val controller2 = BoardTextEditController()
        val tokenA2 = controller2.tokenFor(reqA)!!
        tokenA2.draft = "Old Draft A"
        val tokenB = controller2.tokenFor(reqB)!!
        assertEquals("el-B", tokenB.elementId)
        assertEquals("Initial B", tokenB.draft)
        // Simulated DisposableEffect(tokenA2).onDispose running AFTER reqB arrived:
        assertTrue(controller2.commitOnce(tokenA2) { id, text -> commits.add(id to text) })
        assertEquals(listOf("el-A" to "Old Draft A"), commits)
        assertFalse(tokenB.settled)

        // 3. Explicit cancel blocks subsequent focus loss / onDispose / flushActive from committing
        commits.clear()
        assertTrue(controller2.cancelOnce(tokenB) { cancels += 1 })
        assertEquals(1, cancels)
        assertFalse(controller2.commitOnce(tokenB) { id, text -> commits.add(id to text) })
        assertFalse(controller2.flushActive { id, text -> commits.add(id to text) })
        assertTrue(commits.isEmpty())
    }

    @Test
    fun gestureStateMachineHandlesPalmFirstRestingPalmPrimaryLiftAndZeroJumpPinch() {
        val pen = uniffi.alkemio_ffi.BoardPointerDevice.PEN
        val touch = uniffi.alkemio_ffi.BoardPointerDevice.TOUCH
        val phaseDown = uniffi.alkemio_ffi.BoardPointerPhase.DOWN
        val phaseUp = uniffi.alkemio_ffi.BoardPointerPhase.UP
        val phaseCancel = uniffi.alkemio_ffi.BoardPointerPhase.CANCEL
        val phaseHover = uniffi.alkemio_ffi.BoardPointerPhase.HOVER

        // 1. Palm lands FIRST, then Stylus lands second -> cancels touch stroke once, promotes to PEN, ignores palm!
        val sm1 = BoardGestureStateMachine()
        val a1 = sm1.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 50f, y = 50f, pressed = true, uptimeMs = 1000L)),
            hasActiveTextEdit = true,
        )
        assertEquals(listOf(phaseDown), a1.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase })
        // Touch DOWN must NOT prematurely commit text (in case of palm or pinch)
        assertFalse(a1.any { it is BoardGestureAction.CommitActiveTextEdit })

        val a2 = sm1.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 52f, y = 52f, pressed = true, uptimeMs = 1030L),
                PointerSnapshot(id = 10L, device = pen, x = 200f, y = 200f, pressed = true, uptimeMs = 1030L),
            ),
            hasActiveTextEdit = true,
        )
        assertFalse(sm1.isLocalPanActive)
        assertTrue(sm1.isEditStrokeActive)
        assertEquals(
            listOf(phaseCancel to touch, phaseDown to pen),
            a2.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device },
        )
        assertTrue(a2.any { it is BoardGestureAction.CommitActiveTextEdit })

        // 2. Pen #10 lifts while Palm #1 STILL rests -> immediately emits UP, then Pen #11 starts 2nd stroke while Palm #1 rests!
        val a3 = sm1.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 54f, y = 54f, pressed = true, uptimeMs = 1100L),
                PointerSnapshot(id = 10L, device = pen, x = 250f, y = 250f, pressed = false, uptimeMs = 1100L),
            ),
        )
        assertEquals(listOf(phaseUp to pen), a3.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(sm1.isEditStrokeActive)

        // Resting palm drifting alone does NOT start a touch stroke or pan
        val aPalmDrift = sm1.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 60f, y = 60f, pressed = true, uptimeMs = 1150L)),
        )
        assertTrue(aPalmDrift.isEmpty())

        // 2nd Pen #11 (with Eraser end!) lands while Palm #1 is STILL resting -> starts immediately!
        val a4 = sm1.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 60f, y = 60f, pressed = true, uptimeMs = 1200L),
                PointerSnapshot(id = 11L, device = pen, isEraser = true, x = 300f, y = 300f, pressed = true, uptimeMs = 1200L),
            ),
        )
        assertTrue(a4.contains(BoardGestureAction.SetStylusEraserOverride(true)))
        assertEquals(listOf(phaseDown to pen), a4.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        // Coroutine cancel mid-eraser emits single CANCEL + resets eraser override
        val aCancel = sm1.onCoroutineCancelled()
        assertEquals(listOf(phaseCancel to pen), aCancel.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertTrue(aCancel.contains(BoardGestureAction.SetStylusEraserOverride(false)))
        assertTrue(sm1.onCoroutineCancelled().isEmpty())

        // 3. Primary drawing finger lifts while resting 2nd finger (past 150ms) remains down -> ends stroke cleanly!
        val sm2 = BoardGestureStateMachine()
        sm2.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 100f, y = 100f, pressed = true, uptimeMs = 2000L)),
        )
        // 2nd finger lands at +240ms (> 150ms) -> ignored, finger #1 continues drawing
        val bMove = sm2.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 120f, y = 100f, pressed = true, uptimeMs = 2240L),
                PointerSnapshot(id = 2L, device = touch, x = 400f, y = 400f, pressed = true, uptimeMs = 2240L),
            ),
        )
        assertTrue(sm2.isEditStrokeActive)
        assertEquals(1, bMove.filterIsInstance<BoardGestureAction.EmitMoveBatch>().size)
        // Finger #1 lifts while Finger #2 is STILL pressed -> MUST emit UP at Finger #1, NEVER hand stroke to Finger #2!
        val bUp = sm2.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 130f, y = 100f, pressed = false, uptimeMs = 2300L),
                PointerSnapshot(id = 2L, device = touch, x = 405f, y = 405f, pressed = true, uptimeMs = 2300L),
            ),
        )
        assertEquals(listOf(phaseUp to touch), bUp.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(sm2.isEditStrokeActive)
        // Finger #2 moving afterward while still resting is completely ignored
        val bIgnoreRest = sm2.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 2L, device = touch, x = 420f, y = 420f, pressed = true, uptimeMs = 2350L)),
        )
        assertTrue(bIgnoreRest.isEmpty())

        // 4. 2-finger pinch within 150ms emits single CANCEL, does NOT commit text, and transitions 2->1 finger with ZERO jump!
        val sm3 = BoardGestureStateMachine()
        sm3.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 100f, y = 100f, pressed = true, uptimeMs = 3000L)),
            hasActiveTextEdit = true,
        )
        val cPinch = sm3.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 105f, y = 105f, pressed = true, uptimeMs = 3080L),
                PointerSnapshot(id = 2L, device = touch, x = 205f, y = 205f, pressed = true, uptimeMs = 3080L),
            ),
            zoom = 1.2f,
            panX = 10f,
            panY = 5f,
            centroidX = 155f,
            centroidY = 155f,
            hasActiveTextEdit = true,
        )
        assertEquals(listOf(phaseCancel to touch), cPinch.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(cPinch.any { it is BoardGestureAction.CommitActiveTextEdit })
        assertTrue(sm3.isLocalPanActive)
        // Finger #2 lifts leaving Finger #1 at (105, 105) -> re-anchors with ZERO PanCamera jump!
        val cDropToOne = sm3.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 1L, device = touch, x = 105f, y = 105f, pressed = true, uptimeMs = 3150L),
                PointerSnapshot(id = 2L, device = touch, x = 205f, y = 205f, pressed = false, uptimeMs = 3150L),
            ),
            hasActiveTextEdit = true,
        )
        assertTrue(cDropToOne.isEmpty())
        // Next single-finger move pans smoothly by exact delta (+15, +20)
        val cSmoothPan = sm3.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 120f, y = 125f, pressed = true, uptimeMs = 3180L)),
            hasActiveTextEdit = true,
        )
        assertEquals(listOf(BoardGestureAction.PanCamera(15f, 20f)), cSmoothPan)
        // Final lift emits HOVER camera sync and does NOT commit text after pinch
        val cLift = sm3.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 120f, y = 125f, pressed = false, uptimeMs = 3220L)),
            hasActiveTextEdit = true,
        )
        assertEquals(listOf(phaseHover to touch), cLift.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(cLift.any { it is BoardGestureAction.CommitActiveTextEdit })
    }

    @Test
    fun gestureStateMachineCoversTextToolPreDownCommitHandStylusMousePanConsumedCancelAndHeldPointers() {
        val pen = uniffi.alkemio_ffi.BoardPointerDevice.PEN
        val mouse = uniffi.alkemio_ffi.BoardPointerDevice.MOUSE
        val touch = uniffi.alkemio_ffi.BoardPointerDevice.TOUCH
        val phaseDown = uniffi.alkemio_ffi.BoardPointerPhase.DOWN
        val phaseUp = uniffi.alkemio_ffi.BoardPointerPhase.UP
        val phaseCancel = uniffi.alkemio_ffi.BoardPointerPhase.CANCEL
        val phaseHover = uniffi.alkemio_ffi.BoardPointerPhase.HOVER

        // 1. Finger tap with TEXT tool while editing commits open text strictly BEFORE DOWN, never again on UP!
        val textSm = BoardGestureStateMachine()
        val tDown = textSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 80f, y = 90f, pressed = true, uptimeMs = 1000L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.TEXT,
            hasActiveTextEdit = true,
        )
        assertEquals(2, tDown.size)
        assertEquals(BoardGestureAction.CommitActiveTextEdit, tDown[0])
        assertEquals(phaseDown, (tDown[1] as BoardGestureAction.EmitSample).phase)
        val tUp = textSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 1L, device = touch, x = 80f, y = 90f, pressed = false, previousPressed = true, uptimeMs = 1060L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.TEXT,
            hasActiveTextEdit = true,
        )
        assertEquals(listOf(phaseUp to touch), tUp.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(tUp.any { it is BoardGestureAction.CommitActiveTextEdit })

        // 2. HAND tool pan works smoothly with both Stylus (ignoring resting palm) and Mouse
        val handSm = BoardGestureStateMachine()
        handSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 10L, device = pen, x = 100f, y = 100f, pressed = true, uptimeMs = 2000L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        assertTrue(handSm.isLocalPanActive)
        val penPan = handSm.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 10L, device = pen, x = 135f, y = 120f, pressed = true, previousPressed = true, uptimeMs = 2020L),
                PointerSnapshot(id = 1L, device = touch, x = 20f, y = 20f, pressed = true, uptimeMs = 2020L),
            ),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        assertEquals(listOf(BoardGestureAction.PanCamera(35f, 20f)), penPan)
        val penEnd = handSm.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 10L, device = pen, x = 135f, y = 120f, pressed = false, previousPressed = true, uptimeMs = 2080L),
                PointerSnapshot(id = 1L, device = touch, x = 20f, y = 20f, pressed = true, previousPressed = true, uptimeMs = 2080L),
            ),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        assertEquals(listOf(phaseHover to pen), penEnd.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertFalse(handSm.isLocalPanActive)

        // Mouse HAND pan
        handSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 20L, device = mouse, x = 200f, y = 200f, pressed = true, uptimeMs = 2200L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        val mousePan = handSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 20L, device = mouse, x = 180f, y = 240f, pressed = true, previousPressed = true, uptimeMs = 2220L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        assertEquals(listOf(BoardGestureAction.PanCamera(-20f, 40f)), mousePan)
        val mouseEnd = handSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 20L, device = mouse, x = 180f, y = 240f, pressed = false, previousPressed = true, uptimeMs = 2250L)),
            activeTool = uniffi.alkemio_ffi.BoardTool.HAND,
        )
        assertEquals(listOf(phaseHover to mouse), mouseEnd.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })

        // 3. Consumed release (ACTION_CANCEL) emits CANCEL once and ends stroke cleanly
        val cancelSm = BoardGestureStateMachine()
        cancelSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 30L, device = touch, x = 50f, y = 50f, pressed = true, uptimeMs = 3000L)),
        )
        val consumedRelease = cancelSm.onPointerEvent(
            pointers = listOf(PointerSnapshot(id = 30L, device = touch, x = 55f, y = 55f, pressed = false, previousPressed = true, isConsumed = true, uptimeMs = 3050L)),
        )
        assertEquals(listOf(phaseCancel to touch), consumedRelease.filterIsInstance<BoardGestureAction.EmitSample>().map { it.phase to it.device })
        assertTrue(cancelSm.onCoroutineCancelled().isEmpty())

        // 4. Held pointers (previousPressed = true) on a fresh state machine are NEVER treated as new presses
        val freshSm = BoardGestureStateMachine()
        val heldEvents = freshSm.onPointerEvent(
            pointers = listOf(
                PointerSnapshot(id = 40L, device = pen, x = 100f, y = 100f, pressed = true, previousPressed = true, uptimeMs = 4000L),
                PointerSnapshot(id = 41L, device = touch, x = 200f, y = 200f, pressed = true, previousPressed = true, uptimeMs = 4000L),
            ),
        )
        assertTrue(heldEvents.isEmpty())
        assertFalse(freshSm.isEditStrokeActive)
        assertFalse(freshSm.isLocalPanActive)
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

    @Test
    fun minimapProjectionDragFreezeContrastFallbackCropAndElbowHelpersWork() {
        val bounds = BoardRect(0.0, 0.0, 1000.0, 500.0)
        val proj = BoardMinimapProjection(sceneBounds = bounds, widthPx = 180f, heightPx = 112f, paddingPx = 8f)
        val miniX = proj.sceneToMiniX(420.0)
        val miniY = proj.sceneToMiniY(180.0)
        val back = proj.miniToScene(miniX, miniY)
        assertEquals(420.0, back.x, 1e-3)
        assertEquals(180.0, back.y, 1e-3)

        // Drag-frozen projection ignores shifting live union bounds mid-drag AND honors BoardCameraState's
        // screenX = sceneX * zoom + offsetX sign convention at both zoom = 1.0 and zoom = 2.0!
        val drag = BoardMinimapDragController()
        drag.beginDrag(proj)
        val shiftedLiveProj = BoardMinimapProjection(
            sceneBounds = BoardRect(-2000.0, -2000.0, 6000.0, 4000.0),
            widthPx = 180f,
            heightPx = 112f,
            paddingPx = 8f,
        )
        for (z in listOf(1.0, 2.0)) {
            val baseCam = BoardCameraState(offsetX = 0.0, offsetY = 0.0, zoom = z)
            val panned = drag.cameraForDragPosition(
                miniX = miniX,
                miniY = miniY,
                fallbackProjection = shiftedLiveProj,
                currentCamera = baseCam,
                viewportWidthPx = 400f,
                viewportHeightPx = 200f,
            )
            // Center of viewport (200, 100) MUST map back to the exact frozen scene point (420, 180)!
            assertEquals(420.0, panned.screenToSceneX(200.0), 1e-2)
            assertEquals(180.0, panned.screenToSceneY(100.0), 1e-2)
            // Dragging right on the minimap shifts scene right under center (offsetX becomes more negative)
            val pannedRight = drag.cameraForDragPosition(
                miniX = miniX + 10f,
                miniY = miniY,
                fallbackProjection = shiftedLiveProj,
                currentCamera = baseCam,
                viewportWidthPx = 400f,
                viewportHeightPx = 200f,
            )
            assertTrue(pannedRight.screenToSceneX(200.0) > panned.screenToSceneX(200.0))
        }
        drag.endDrag()
        assertEquals(null, drag.frozenProjection)

        // Minimap contrast rules: frames >= 5.9:1 on light & dark boards; pale/near-bg strokes get visible fallback
        val lightBg = 0xFFF8F9FA.toInt()
        val darkBg = 0xFF1A1D21.toInt()
        assertEquals(0xFF475569.toInt(), minimapStrokeArgb("#CCCCCC", lightBg, isFrame = true, isSelected = false))
        assertEquals(0xFFCBD5E1.toInt(), minimapStrokeArgb("#333333", darkBg, isFrame = true, isSelected = false))
        assertTrue(contrastRatioArgb(0xFF475569.toInt(), lightBg) >= 5.9)
        assertTrue(contrastRatioArgb(0xFFCBD5E1.toInt(), darkBg) >= 5.9)
        assertEquals(0xFF0B7285.toInt(), minimapStrokeArgb("#000000", lightBg, isFrame = false, isSelected = true))
        assertEquals(0xFF2EC4DA.toInt(), minimapStrokeArgb("#000000", darkBg, isFrame = false, isSelected = true))
        // Pale stroke on light bg -> dark slate fallback; dark stroke on dark bg -> light slate fallback
        assertEquals(0xFF334155.toInt(), minimapStrokeArgb("#F1F5F9", lightBg, isFrame = false, isSelected = false))
        assertEquals(0xFFE2E8F0.toInt(), minimapStrokeArgb("#22252A", darkBg, isFrame = false, isSelected = false))

        // Authoritative Image Crop & Elbow Segment Pin helpers
        val freshCrop = computeDefaultImageCrop(currentCrop = null, itemWidth = 500.0, itemHeight = 300.0)
        assertEquals(50.0, freshCrop.x, 1e-6)
        assertEquals(30.0, freshCrop.y, 1e-6)
        assertEquals(400.0, freshCrop.width, 1e-6)
        assertEquals(240.0, freshCrop.height, 1e-6)
        assertEquals(500.0, freshCrop.naturalWidth, 1e-6)
        val reCrop = computeDefaultImageCrop(
            currentCrop = freshCrop.copy(naturalWidth = 1000.0, naturalHeight = 600.0),
            itemWidth = 200.0,
            itemHeight = 120.0,
        )
        assertEquals(1000.0, reCrop.naturalWidth, 1e-6)

        assertEquals(null, pickMiddleElbowSegment(listOf(0uL, 1uL)))
        assertEquals(3uL, pickMiddleElbowSegment(listOf(1uL, 2uL, 3uL, 4uL)))
        assertEquals(2uL, pickMiddleElbowSegment(listOf(2uL)))
    }

    @Test
    fun textLineAnchorUsesOpXDirectlyForLeftCenterAndRightAlignment() {
        val leftOp = AkdlOp.TextLine(
            fontId = 1,
            size = 16.0,
            argb = 0xFF000000.toInt(),
            x = 0.0,
            baseline = 14.0,
            width = 120.0,
            align = AkdlDecoder.ALIGN_LEFT,
            text = "Left",
        )
        val centerOp = leftOp.copy(x = 60.0, align = AkdlDecoder.ALIGN_CENTER, text = "Center")
        val rightOp = leftOp.copy(x = 120.0, align = AkdlDecoder.ALIGN_RIGHT, text = "Right")

        assertEquals(android.graphics.Paint.Align.LEFT, resolveTextLinePaintAlign(leftOp.align))
        assertEquals(0f, resolveTextLineDrawX(leftOp), 1e-4f)

        assertEquals(android.graphics.Paint.Align.CENTER, resolveTextLinePaintAlign(centerOp.align))
        assertEquals(60f, resolveTextLineDrawX(centerOp), 1e-4f)

        assertEquals(android.graphics.Paint.Align.RIGHT, resolveTextLinePaintAlign(rightOp.align))
        assertEquals(120f, resolveTextLineDrawX(rightOp), 1e-4f)
    }
}
