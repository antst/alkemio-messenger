package io.alkem.messenger.ui.collab

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.BoardMinimap
import uniffi.alkemio_ffi.BoardPoint
import uniffi.alkemio_ffi.BoardRect
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * Pure deterministic projection between Whiteboard scene coordinates and minimap view pixels
 * (`WP-COLLAB-4b`).
 */
internal data class BoardMinimapProjection(
    val sceneBounds: BoardRect,
    val widthPx: Float,
    val heightPx: Float,
    val paddingPx: Float,
) {
    val scale: Double
    val originX: Double
    val originY: Double

    init {
        val availW = max(1.0, widthPx.toDouble() - paddingPx * 2.0)
        val availH = max(1.0, heightPx.toDouble() - paddingPx * 2.0)
        val sw = max(1.0, sceneBounds.width)
        val sh = max(1.0, sceneBounds.height)
        scale = min(availW / sw, availH / sh)
        val drawnW = sw * scale
        val drawnH = sh * scale
        originX = paddingPx + (availW - drawnW) * 0.5
        originY = paddingPx + (availH - drawnH) * 0.5
    }

    fun sceneToMiniX(x: Double): Float = (originX + (x - sceneBounds.x) * scale).toFloat()
    fun sceneToMiniY(y: Double): Float = (originY + (y - sceneBounds.y) * scale).toFloat()

    fun sceneRectToMini(rect: BoardRect): Pair<Offset, Size> {
        val left = sceneToMiniX(rect.x)
        val top = sceneToMiniY(rect.y)
        val w = max(2f, (rect.width * scale).toFloat())
        val h = max(2f, (rect.height * scale).toFloat())
        return Offset(left, top) to Size(w, h)
    }

    fun miniToScene(miniX: Float, miniY: Float): BoardPoint = BoardPoint(
        x = sceneBounds.x + (miniX.toDouble() - originX) / max(scale, 1e-6),
        y = sceneBounds.y + (miniY.toDouble() - originY) / max(scale, 1e-6),
    )

    companion object {
        fun computeUnionBounds(
            minimap: BoardMinimap?,
            fallbackSceneBounds: BoardRect?,
            viewport: BoardRect,
            marginScene: Double = 24.0,
        ): BoardRect {
            val base = minimap?.sceneBounds
                ?: fallbackSceneBounds
                ?: BoardRect(0.0, 0.0, 800.0, 500.0)
            val minX = min(base.x, viewport.x) - marginScene
            val minY = min(base.y, viewport.y) - marginScene
            val maxX = max(base.x + base.width, viewport.x + viewport.width) + marginScene
            val maxY = max(base.y + base.height, viewport.y + viewport.height) + marginScene
            return BoardRect(
                x = minX,
                y = minY,
                width = max(1.0, maxX - minX),
                height = max(1.0, maxY - minY),
            )
        }
    }
}

/**
 * Pure drag-frozen minimap camera navigation controller (`WP-COLLAB-4b`).
 *
 * Freezes the minimap projection at pointer-down so dragging the viewport rectangle NEVER triggers
 * feedback-loop runaway acceleration from recomputing `sceneBounds.union(liveViewport)` mid-drag!
 */
internal class BoardMinimapDragController {
    var frozenProjection: BoardMinimapProjection? = null
        private set

    fun beginDrag(projection: BoardMinimapProjection) {
        frozenProjection = projection
    }

    fun cameraForDragPosition(
        miniX: Float,
        miniY: Float,
        fallbackProjection: BoardMinimapProjection,
        currentCamera: BoardCameraState,
        viewportWidthPx: Float,
        viewportHeightPx: Float,
    ): BoardCameraState {
        val proj = frozenProjection ?: fallbackProjection
        val targetScene = proj.miniToScene(miniX, miniY)
        // BoardCameraState maps screenX = sceneX * zoom + offsetX, so centering targetScene at
        // (viewportW / 2, viewportH / 2) sets offset = viewport / 2 - targetScene * zoom.
        return currentCamera.copy(
            offsetX = viewportWidthPx.toDouble() * 0.5 - targetScene.x * currentCamera.zoom,
            offsetY = viewportHeightPx.toDouble() * 0.5 - targetScene.y * currentCamera.zoom,
        )
    }

    fun endDrag() {
        frozenProjection = null
    }
}

internal fun relativeLuminanceArgb(argb: Int): Double {
    fun linear(channel: Int): Double {
        val c = channel / 255.0
        return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
    }
    val r = linear((argb ushr 16) and 0xFF)
    val g = linear((argb ushr 8) and 0xFF)
    val b = linear(argb and 0xFF)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

internal fun contrastRatioArgb(a: Int, b: Int): Double {
    val l1 = relativeLuminanceArgb(a)
    val l2 = relativeLuminanceArgb(b)
    val hi = max(l1, l2)
    val lo = min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)
}

/**
 * Guarantees visible minimap stroke contrast against the authored board background:
 * - Frame outlines always use full-opacity `#475569` on light boards / `#CBD5E1` on dark boards (`>= 5.9:1`).
 * - Pale or near-background element strokes fall back to `#334155` (light) / `#E2E8F0` (dark).
 */
internal fun minimapStrokeArgb(
    strokeHex: String,
    boardBgArgb: Int,
    isFrame: Boolean,
    isSelected: Boolean,
): Int {
    val isLightBoard = isLightArgb(boardBgArgb)
    if (isSelected) {
        return boardOverlayAccentArgb(boardBgArgb)
    }
    if (isFrame) {
        return if (isLightBoard) 0xFF475569.toInt() else 0xFFCBD5E1.toInt()
    }
    val fallback = if (isLightBoard) 0xFF334155.toInt() else 0xFFE2E8F0.toInt()
    val parsed = parseBoardColor(strokeHex, fallback)
    val alpha = (parsed ushr 24) and 0xFF
    val opaque = (parsed and 0x00FFFFFF) or 0xFF000000.toInt()
    return if (alpha < 96 || contrastRatioArgb(opaque, boardBgArgb) < 2.5) {
        fallback
    } else {
        opaque
    }
}

/**
 * Toggleable drag-frozen Whiteboard Minimap card (`180×112 dp`, bottom-right above Zoom HUD on Tablet).
 * - Paints the interior with the board's authored background in BOTH Light & Dark.
 * - Uses `>= 3:1` outer card border in both Light & Dark.
 * - Freezes projection during drag so click/drag pans the local camera smoothly with zero runaway
 *   acceleration and zero per-frame FFI churn.
 */
@Composable
internal fun FloatingBoardMinimap(
    minimap: BoardMinimap?,
    backgroundColor: String,
    sceneBounds: BoardRect?,
    camera: BoardCameraState,
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    onPanCameraLocal: (BoardCameraState) -> Unit,
    onCommitCamera: (BoardCameraState) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val density = LocalDensity.current
    val widthDp = 180.dp
    val heightDp = 112.dp
    val widthPx = with(density) { widthDp.toPx() }
    val heightPx = with(density) { heightDp.toPx() }
    val paddingPx = with(density) { 8.dp.toPx() }
    val frameDashPx = with(density) { PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 2.5.dp.toPx()), 0f) }

    val boardBgArgb = remember(backgroundColor) { parseBoardColor(backgroundColor, 0xFFF8F9FA.toInt()) }
    val overlayAccentArgb = remember(boardBgArgb) { boardOverlayAccentArgb(boardBgArgb) }
    val liveViewport = if (viewportWidthPx > 1f && viewportHeightPx > 1f) {
        camera.visibleSceneRect(viewportWidthPx, viewportHeightPx)
    } else {
        minimap?.viewport ?: BoardRect(0.0, 0.0, 800.0, 500.0)
    }

    val liveProjection = remember(minimap?.sceneBounds, sceneBounds, liveViewport, widthPx, heightPx, paddingPx) {
        val unionBounds = BoardMinimapProjection.computeUnionBounds(
            minimap = minimap,
            fallbackSceneBounds = sceneBounds,
            viewport = liveViewport,
        )
        BoardMinimapProjection(
            sceneBounds = unionBounds,
            widthPx = widthPx,
            heightPx = heightPx,
            paddingPx = paddingPx,
        )
    }

    val dragController = remember { BoardMinimapDragController() }
    var activeFrozenProj by remember { mutableStateOf<BoardMinimapProjection?>(null) }
    val displayProjection = activeFrozenProj ?: liveProjection

    val latestLiveProj by rememberUpdatedState(liveProjection)
    val latestCamera by rememberUpdatedState(camera)
    val latestViewportW by rememberUpdatedState(viewportWidthPx)
    val latestViewportH by rememberUpdatedState(viewportHeightPx)
    val latestOnPanLocal by rememberUpdatedState(onPanCameraLocal)
    val latestOnCommit by rememberUpdatedState(onCommitCamera)

    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
    val innerShape = RoundedCornerShape(ClarityRadius.r6.dp)
    val outerBorderColor = if (isLightArgb(boardBgArgb)) Color(0xFF475569) else Color(0xFF9AA3AD)

    Box(
        modifier = modifier
            .size(width = widthDp, height = heightDp)
            .shadow(6.dp, cardShape)
            .clip(cardShape)
            .background(colors.surfaceOverlay)
            .border(1.5.dp, outerBorderColor, cardShape)
            .padding(3.dp)
            .clip(innerShape)
            .semantics { contentDescription = ClarityStrings.boardViewMinimap }
            .pointerInput(widthPx, heightPx) {
                awaitPointerEventScope {
                    var dragging = false
                    var lastAppliedCamera = latestCamera
                    while (true) {
                        val event = awaitPointerEvent()
                        val primary = event.changes.firstOrNull() ?: continue
                        if (primary.pressed) {
                            if (!dragging) {
                                dragging = true
                                val frozen = latestLiveProj
                                dragController.beginDrag(frozen)
                                activeFrozenProj = frozen
                            }
                            if (latestViewportW > 1f && latestViewportH > 1f) {
                                val nextCam = dragController.cameraForDragPosition(
                                    miniX = primary.position.x,
                                    miniY = primary.position.y,
                                    fallbackProjection = latestLiveProj,
                                    currentCamera = latestCamera,
                                    viewportWidthPx = latestViewportW,
                                    viewportHeightPx = latestViewportH,
                                )
                                lastAppliedCamera = nextCam
                                latestOnPanLocal(nextCam)
                            }
                            event.changes.forEach { it.consume() }
                        } else if (dragging) {
                            dragging = false
                            dragController.endDrag()
                            activeFrozenProj = null
                            latestOnCommit(lastAppliedCamera)
                            event.changes.forEach { it.consume() }
                        }
                    }
                }
            },
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            // Paint minimap interior with authored board background in BOTH Light & Dark
            drawRect(color = Color(boardBgArgb))

            val items = minimap?.items.orEmpty()
            for (item in items) {
                val (topLeft, sz) = displayProjection.sceneRectToMini(item.bounds)
                val corner = CornerRadius(if (item.isFrame) 2.dp.toPx() else 1.5.dp.toPx())
                val fillHex = item.fillColor
                if (!fillHex.isNullOrBlank() && !fillHex.equals("transparent", ignoreCase = true)) {
                    val parsedFill = parseBoardColor(fillHex, 0)
                    val alphaByte = (parsedFill ushr 24) and 0xFF
                    if (alphaByte > 0) {
                        val effectiveAlpha = ((alphaByte / 255f) * 0.85f).coerceIn(0.18f, 0.85f)
                        drawRoundRect(
                            color = Color(parsedFill).copy(alpha = effectiveAlpha),
                            topLeft = topLeft,
                            size = sz,
                            cornerRadius = corner,
                        )
                    }
                }
                val strokeColor = Color(
                    minimapStrokeArgb(
                        strokeHex = item.strokeColor,
                        boardBgArgb = boardBgArgb,
                        isFrame = item.isFrame,
                        isSelected = item.isSelected,
                    ),
                )
                drawRoundRect(
                    color = strokeColor,
                    topLeft = topLeft,
                    size = sz,
                    cornerRadius = corner,
                    style = Stroke(
                        width = when {
                            item.isSelected -> 1.5.dp.toPx()
                            item.isFrame -> 1.25.dp.toPx()
                            else -> 1.dp.toPx()
                        },
                        pathEffect = if (item.isFrame && !item.isSelected) frameDashPx else null,
                    ),
                )
            }

            // Live viewport rectangle in board-luminance high-contrast accent
            val (vpTopLeft, vpSize) = displayProjection.sceneRectToMini(liveViewport)
            val vpCorner = CornerRadius(2.dp.toPx())
            val accentColor = Color(overlayAccentArgb)
            drawRoundRect(
                color = accentColor.copy(alpha = 0.16f),
                topLeft = vpTopLeft,
                size = vpSize,
                cornerRadius = vpCorner,
            )
            drawRoundRect(
                color = accentColor,
                topLeft = vpTopLeft,
                size = vpSize,
                cornerRadius = vpCorner,
                style = Stroke(width = 1.75.dp.toPx()),
            )
        }
    }
}
