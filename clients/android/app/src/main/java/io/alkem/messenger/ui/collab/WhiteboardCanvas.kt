package io.alkem.messenger.ui.collab

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Color as AndroidColor
import android.graphics.DashPathEffect
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.util.LruCache
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.isAltPressed
import androidx.compose.ui.input.pointer.isCtrlPressed
import androidx.compose.ui.input.pointer.isShiftPressed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.BoardFloatingReaction
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.ui.timeline.LocalImageDecodePolicy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.BoardCamera
import uniffi.alkemio_ffi.BoardDrawItem
import uniffi.alkemio_ffi.BoardFrameInfo
import uniffi.alkemio_ffi.BoardHandleKind
import uniffi.alkemio_ffi.BoardLayer
import uniffi.alkemio_ffi.BoardModifiers
import uniffi.alkemio_ffi.BoardOverlay
import uniffi.alkemio_ffi.BoardPoint
import uniffi.alkemio_ffi.BoardPointerDevice
import uniffi.alkemio_ffi.BoardPointerPhase
import uniffi.alkemio_ffi.BoardPointerSample
import uniffi.alkemio_ffi.BoardRect
import uniffi.alkemio_ffi.BoardSearchHit
import uniffi.alkemio_ffi.BoardSelectionBox
import uniffi.alkemio_ffi.BoardSnapGuide
import uniffi.alkemio_ffi.BoardTextEditRequest
import uniffi.alkemio_ffi.BoardTool
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Pure-math local camera for the native Whiteboard viewer.
 * All pan/zoom/fit math runs locally on the UI thread with zero FFI calls per frame.
 *
 * Transform mapping:
 * `screenX = sceneX * zoom + offsetX`
 * `screenY = sceneY * zoom + offsetY`
 */
data class BoardCameraState(
    val offsetX: Double = 0.0,
    val offsetY: Double = 0.0,
    val zoom: Double = 1.0,
) {
    fun sceneToScreenX(sx: Double): Float = (sx * zoom + offsetX).toFloat()
    fun sceneToScreenY(sy: Double): Float = (sy * zoom + offsetY).toFloat()

    fun screenToSceneX(px: Double): Double = (px - offsetX) / zoom
    fun screenToSceneY(py: Double): Double = (py - offsetY) / zoom

    /**
     * Converts local camera to Rust [BoardCamera] in logical dp coordinates so
     * `origin + (px / density) / (zoom / density)` equals the exact scene coordinate
     * while Rust's handle hit-test radii remain consistent in logical dp across all DPIs.
     */
    fun toFfiCamera(density: Float): BoardCamera {
        val d = density.toDouble().coerceAtLeast(1.0)
        return BoardCamera(
            origin = BoardPoint(x = -offsetX / zoom, y = -offsetY / zoom),
            zoom = zoom / d,
        )
    }

    fun visibleSceneRect(viewportWidthPx: Float, viewportHeightPx: Float): BoardRect {
        val w = viewportWidthPx.toDouble().coerceAtLeast(1.0)
        val h = viewportHeightPx.toDouble().coerceAtLeast(1.0)
        val left = screenToSceneX(0.0)
        val top = screenToSceneY(0.0)
        return BoardRect(
            x = left,
            y = top,
            width = w / zoom,
            height = h / zoom,
        )
    }

    fun panBy(dxPx: Float, dyPx: Float): BoardCameraState = copy(
        offsetX = offsetX + dxPx.toDouble(),
        offsetY = offsetY + dyPx.toDouble(),
    )

    fun zoomAround(factor: Double, pivotXPx: Float, pivotYPx: Float): BoardCameraState {
        val targetZoom = (zoom * factor).coerceIn(MIN_ZOOM, MAX_ZOOM)
        val actualFactor = targetZoom / zoom
        val px = pivotXPx.toDouble()
        val py = pivotYPx.toDouble()
        return BoardCameraState(
            offsetX = px - (px - offsetX) * actualFactor,
            offsetY = py - (py - offsetY) * actualFactor,
            zoom = targetZoom,
        )
    }

    fun withZoomAtCenter(targetZoom: Double, viewportWidthPx: Float, viewportHeightPx: Float): BoardCameraState {
        val clamped = targetZoom.coerceIn(MIN_ZOOM, MAX_ZOOM)
        return zoomAround(clamped / zoom, viewportWidthPx * 0.5f, viewportHeightPx * 0.5f)
    }

    fun isContentVisible(sceneBounds: BoardRect?, viewportWidthPx: Float, viewportHeightPx: Float): Boolean {
        if (sceneBounds == null || sceneBounds.width <= 0.0 || sceneBounds.height <= 0.0) return true
        val visible = visibleSceneRect(viewportWidthPx, viewportHeightPx)
        val intersectsX = visible.x < sceneBounds.x + sceneBounds.width &&
            visible.x + visible.width > sceneBounds.x
        val intersectsY = visible.y < sceneBounds.y + sceneBounds.height &&
            visible.y + visible.height > sceneBounds.y
        return intersectsX && intersectsY
    }

    companion object {
        const val MIN_ZOOM: Double = 0.1
        const val MAX_ZOOM: Double = 10.0

        fun fitRect(
            rect: BoardRect,
            viewportWidthPx: Float,
            viewportHeightPx: Float,
            paddingPx: Float,
            maxAutoZoom: Double = 2.0,
            leftInsetPx: Float = 0f,
            topInsetPx: Float = 0f,
        ): BoardCameraState {
            val vw = viewportWidthPx.toDouble().coerceAtLeast(1.0)
            val vh = viewportHeightPx.toDouble().coerceAtLeast(1.0)
            val insetL = leftInsetPx.toDouble().coerceIn(0.0, vw * 0.45)
            val insetT = topInsetPx.toDouble().coerceIn(0.0, vh * 0.3)
            val effW = (vw - insetL).coerceAtLeast(1.0)
            val effH = (vh - insetT).coerceAtLeast(1.0)
            val pad = paddingPx.toDouble().coerceIn(0.0, min(effW, effH) * 0.35)
            val availW = (effW - pad * 2.0).coerceAtLeast(1.0)
            val availH = (effH - pad * 2.0).coerceAtLeast(1.0)
            val rw = rect.width.coerceAtLeast(1.0)
            val rh = rect.height.coerceAtLeast(1.0)
            val zoom = min(availW / rw, availH / rh).coerceIn(MIN_ZOOM, maxAutoZoom)
            val cx = rect.x + rw * 0.5
            val cy = rect.y + rh * 0.5
            return BoardCameraState(
                offsetX = insetL + effW * 0.5 - cx * zoom,
                offsetY = insetT + effH * 0.5 - cy * zoom,
                zoom = zoom,
            )
        }
    }
}

private data class DecodedItemKey(val id: String, val epoch: ULong)

private data class TilePatternKey(
    val argb: Int,
    val sizeBits: Long,
    val widthBits: Long,
    val edgeYBits: Long,
    val middleYBits: Long,
    val zigzag: Boolean,
    val tilePx: Int,
)

private data class CachedTileShader(
    val bitmap: Bitmap,
    val shader: BitmapShader,
    val scale: Float,
)

/**
 * Retained native Android `Canvas` renderer for AKDL v1/v2 Whiteboard scenes.
 * - Decodes AKDL bytes once per `(id, epoch)` into a bounded LRU cache.
 * - Renders `TILE_FILL` (tag 12) via native clipped `BitmapShader` (`TileMode.REPEAT`) with `Matrix` rotation.
 * - Frustum-culls draw items against the visible scene rectangle.
 * - Draws constant screen-size overlays (frame labels, laser trails, remote cursors, reactions).
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun WhiteboardCanvas(
    backgroundColor: String,
    itemsById: Map<String, BoardDrawItem>,
    order: List<String>,
    frames: List<BoardFrameInfo>,
    overlay: BoardOverlay?,
    resolvedAssetPaths: Map<String, String>,
    reactions: List<BoardFloatingReaction>,
    camera: BoardCameraState,
    sceneBounds: BoardRect?,
    onCameraChange: (BoardCameraState, userInitiated: Boolean) -> Unit,
    onViewportSizeChange: (Float, Float) -> Unit,
    modifier: Modifier = Modifier,
    isEditable: Boolean = false,
    activeTool: BoardTool = BoardTool.SELECT,
    fingerDrawEnabled: Boolean = true,
    textEdit: BoardTextEditRequest? = null,
    textEditController: BoardTextEditController = remember { BoardTextEditController() },
    findHits: List<BoardSearchHit> = emptyList(),
    findActiveIndex: Int = -1,
    onPointerBatch: (List<BoardPointerSample>, BoardCamera) -> Unit = { _, _ -> },
    onStylusEraserToolOverride: (active: Boolean) -> Unit = {},
    onCommitTextEdit: (elementId: String, text: String) -> Unit = { _, _ -> },
    onCancelTextEdit: () -> Unit = {},
) {
    val colors = ClarityTheme.colors
    val density = LocalDensity.current
    val densityScale = density.density

    val latestCamera by rememberUpdatedState(camera)
    val latestSceneBounds by rememberUpdatedState(sceneBounds)
    val latestOnCameraChange by rememberUpdatedState(onCameraChange)
    val latestResolvedPaths by rememberUpdatedState(resolvedAssetPaths)
    val latestIsEditable by rememberUpdatedState(isEditable)
    val latestActiveTool by rememberUpdatedState(activeTool)
    val latestFingerDraw by rememberUpdatedState(fingerDrawEnabled)
    val latestTextEdit by rememberUpdatedState(textEdit)
    val latestOnPointerBatch by rememberUpdatedState(onPointerBatch)
    val latestOnStylusEraserOverride by rememberUpdatedState(onStylusEraserToolOverride)
    val latestOnCommitTextEdit by rememberUpdatedState(onCommitTextEdit)
    val activeTextToken = textEditController.tokenFor(if (isEditable) textEdit else null)

    val decodedCache = remember { LruCache<DecodedItemKey, List<AkdlOp>>(2048) }
    val tileCache = remember { LruCache<TilePatternKey, CachedTileShader>(64) }
    val imageCoordinator = remember {
        // Standard Android LruCache heap-fraction sizing (1/8 of JVM maxMemory in KiB)
        val cacheSizeKb = ((Runtime.getRuntime().maxMemory() / 1024L) / 8L)
            .toInt()
            .coerceIn(4 * 1024, 128 * 1024)
        BoardImageDecodeCoordinator<Bitmap>(
            maxSizeKb = cacheSizeKb,
            sizeOfKb = { bmp -> (bmp.allocationByteCount / 1024).coerceAtLeast(1) },
        )
    }
    var assetBitmapVersion by remember { mutableIntStateOf(0) }
    val decodeTrigger = remember { Channel<Unit>(Channel.CONFLATED) }

    // Reset eviction guard & enqueue newly resolved board image assets
    LaunchedEffect(resolvedAssetPaths) {
        imageCoordinator.resetEvictionGuard()
        var queued = false
        for ((fileId, path) in resolvedAssetPaths) {
            if (imageCoordinator.requestDecodeIfNeeded(fileId, path)) {
                queued = true
            }
        }
        if (queued) {
            decodeTrigger.trySend(Unit)
        }
    }

    // After camera settles on a new viewport, allow previously evicted visible images one fresh decode pass
    LaunchedEffect(camera) {
        delay(60L)
        if (imageCoordinator.resetEvictionGuard()) {
            assetBitmapVersion += 1
        }
    }

    // Single background decode worker handling initial loads and bounded on-demand re-decodes
    LaunchedEffect(Unit) {
        for (signal in decodeTrigger) {
            if (signal == Unit) {
                while (true) {
                    val batch = imageCoordinator.drainPendingBatch()
                    if (batch.isEmpty()) break
                    var decodedAny = false
                    for (fileId in batch) {
                        val path = latestResolvedPaths[fileId] ?: continue
                        if (!imageCoordinator.shouldDecodeNow(fileId, path)) continue
                        val bmp = if (LocalImageDecodePolicy.allowSynchronousDecodeForTests) {
                            decodeBoardBitmapBounded(path, maxByteBudget = imageCoordinator.maxSingleItemBytes)
                        } else {
                            withContext(Dispatchers.IO) {
                                decodeBoardBitmapBounded(path, maxByteBudget = imageCoordinator.maxSingleItemBytes)
                            }
                        }
                        if (bmp != null) {
                            if (imageCoordinator.put(fileId, bmp)) {
                                decodedAny = true
                            }
                        } else {
                            imageCoordinator.markDecodeFailed(fileId, path)
                        }
                    }
                    if (decodedAny) {
                        assetBitmapVersion += 1
                    }
                }
            }
        }
    }

    val renderer = remember { BoardNativeRenderer(decodedCache, tileCache) }

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val viewportWidthPx = constraints.maxWidth.toFloat().coerceAtLeast(1f)
        val viewportHeightPx = constraints.maxHeight.toFloat().coerceAtLeast(1f)

        LaunchedEffect(viewportWidthPx, viewportHeightPx) {
            onViewportSizeChange(viewportWidthPx, viewportHeightPx)
        }

        val fallbackBgArgb = colors.surfaceCanvas.toArgb()
        val boardBgArgb = remember(backgroundColor, fallbackBgArgb) {
            parseBoardColor(backgroundColor, fallbackBgArgb)
        }
        val surfaceRaisedArgb = colors.surfaceRaised.toArgb()
        val separatorArgb = colors.separator.toArgb()
        val textPrimaryArgb = colors.textPrimary.toArgb()
        val textSecondaryArgb = colors.textSecondary.toArgb()
        val accentArgb = colors.accent.toArgb()

        val pointerModifier = if (isEditable) {
            Modifier.pointerInput(densityScale) {
                val invDensity = 1.0 / densityScale.toDouble().coerceAtLeast(1.0)
                val sm = BoardGestureStateMachine(densityScale = densityScale)

                fun toDevice(type: PointerType): BoardPointerDevice = when (type) {
                    PointerType.Stylus,
                    PointerType.Eraser,
                    -> BoardPointerDevice.PEN
                    PointerType.Mouse -> BoardPointerDevice.MOUSE
                    else -> BoardPointerDevice.TOUCH
                }

                fun toModifiers(event: androidx.compose.ui.input.pointer.PointerEvent): BoardModifiers =
                    BoardModifiers(
                        shift = event.keyboardModifiers.isShiftPressed,
                        alt = event.keyboardModifiers.isAltPressed,
                        control = event.keyboardModifiers.isCtrlPressed,
                    )

                fun makeSample(
                    x: Float,
                    y: Float,
                    phase: BoardPointerPhase,
                    device: BoardPointerDevice,
                    modifiers: BoardModifiers,
                    pressure: Float,
                    clickCount: Int = 1,
                ) = BoardPointerSample(
                    position = BoardPoint(x * invDensity, y * invDensity),
                    phase = phase,
                    device = device,
                    modifiers = modifiers,
                    pressure = pressure.toDouble().coerceIn(0.0, 1.0),
                    predicted = false,
                    clickCount = clickCount.coerceIn(0, 255).toUByte(),
                )

                fun dispatchActions(
                    actions: List<BoardGestureAction>,
                    mods: BoardModifiers,
                ) {
                    for (action in actions) {
                        when (action) {
                            is BoardGestureAction.SetStylusEraserOverride -> {
                                latestOnStylusEraserOverride(action.active)
                            }
                            BoardGestureAction.CommitActiveTextEdit -> {
                                textEditController.flushActive(latestOnCommitTextEdit)
                            }
                            is BoardGestureAction.EmitSample -> {
                                val sample = makeSample(
                                    x = action.x,
                                    y = action.y,
                                    phase = action.phase,
                                    device = action.device,
                                    modifiers = mods,
                                    pressure = action.pressure,
                                    clickCount = action.clickCount,
                                )
                                latestOnPointerBatch(listOf(sample), latestCamera.toFfiCamera(densityScale))
                            }
                            is BoardGestureAction.EmitMoveBatch -> {
                                if (action.points.isNotEmpty()) {
                                    val samples = action.points.map { (px, py) ->
                                        makeSample(
                                            x = px,
                                            y = py,
                                            phase = BoardPointerPhase.MOVE,
                                            device = action.device,
                                            modifiers = mods,
                                            pressure = action.pressure,
                                        )
                                    }
                                    latestOnPointerBatch(samples, latestCamera.toFfiCamera(densityScale))
                                }
                            }
                            is BoardGestureAction.PanCamera -> {
                                latestOnCameraChange(latestCamera.panBy(action.dx, action.dy), true)
                            }
                            is BoardGestureAction.TransformCamera -> {
                                var next = latestCamera.panBy(action.dx, action.dy)
                                if (action.zoom != 1f && action.zoom.isFinite() && action.zoom > 0f &&
                                    action.centroidX.isFinite() && action.centroidY.isFinite()
                                ) {
                                    next = next.zoomAround(action.zoom.toDouble(), action.centroidX, action.centroidY)
                                }
                                latestOnCameraChange(next, true)
                            }
                        }
                    }
                }

                // Loop continuously in awaitPointerEventScope (NOT awaitEachGesture) so a resting palm
                // never blocks subsequent Stylus/Eraser strokes after a pen lift.
                awaitPointerEventScope {
                    var lastMods = BoardModifiers(shift = false, alt = false, control = false)
                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            val mods = toModifiers(event)
                            lastMods = mods
                            val snapshots = event.changes.map { ch ->
                                PointerSnapshot(
                                    id = ch.id.value,
                                    device = toDevice(ch.type),
                                    isEraser = ch.type == PointerType.Eraser,
                                    x = ch.position.x,
                                    y = ch.position.y,
                                    pressure = ch.pressure,
                                    pressed = ch.pressed,
                                    previousPressed = ch.previousPressed,
                                    isConsumed = ch.isConsumed,
                                    uptimeMs = ch.uptimeMillis,
                                    historical = if (ch.historical.isEmpty()) {
                                        emptyList()
                                    } else {
                                        ch.historical.map { it.position.x to it.position.y }
                                    },
                                )
                            }
                            val zoom = if (event.changes.count { it.pressed } >= 2) event.calculateZoom() else 1f
                            val pan = if (event.changes.count { it.pressed } >= 2) event.calculatePan() else Offset.Zero
                            val centroid = if (event.changes.count { it.pressed } >= 2) {
                                event.calculateCentroid(useCurrent = true)
                            } else {
                                Offset.Unspecified
                            }
                            val actions = sm.onPointerEvent(
                                pointers = snapshots,
                                isExit = event.type == PointerEventType.Exit,
                                zoom = zoom,
                                panX = pan.x,
                                panY = pan.y,
                                centroidX = if (centroid != Offset.Unspecified) centroid.x else Float.NaN,
                                centroidY = if (centroid != Offset.Unspecified) centroid.y else Float.NaN,
                                isEditable = latestIsEditable,
                                activeTool = latestActiveTool,
                                fingerDrawEnabled = latestFingerDraw,
                                hasActiveTextEdit = latestTextEdit != null,
                            )
                            if (actions.isNotEmpty()) {
                                dispatchActions(actions, mods)
                                event.changes.forEach { it.consume() }
                            }
                        }
                    } finally {
                        // Guaranteed single CANCEL + eraser reset if pointerInput is cancelled/disposed mid-stroke
                        val cleanup = sm.onCoroutineCancelled()
                        if (cleanup.isNotEmpty()) {
                            dispatchActions(cleanup, lastMods)
                        }
                    }
                }
            }
        } else {
            Modifier
                .pointerInput(Unit) {
                    detectTransformGestures { centroid, pan, zoom, _ ->
                        var next = latestCamera.panBy(pan.x, pan.y)
                        if (zoom != 1f && zoom.isFinite() && zoom > 0f) {
                            next = next.zoomAround(zoom.toDouble(), centroid.x, centroid.y)
                        }
                        latestOnCameraChange(next, true)
                    }
                }
                .pointerInput(viewportWidthPx, viewportHeightPx) {
                    detectTapGestures(
                        onDoubleTap = { tapOffset ->
                            val cur = latestCamera
                            val bounds = latestSceneBounds
                            val next = if (cur.zoom > 1.35 * densityScale && bounds != null) {
                                BoardCameraState.fitRect(
                                    rect = bounds,
                                    viewportWidthPx = viewportWidthPx,
                                    viewportHeightPx = viewportHeightPx,
                                    paddingPx = 36f * densityScale,
                                )
                            } else {
                                cur.zoomAround(1.75, tapOffset.x, tapOffset.y)
                            }
                            latestOnCameraChange(next, true)
                        },
                    )
                }
        }

        Canvas(
            modifier = Modifier
                .fillMaxSize()
                .clipToBounds()
                .then(pointerModifier),
        ) {
            // Read assetBitmapVersion so newly decoded images trigger a redraw
            val bitmapGen = assetBitmapVersion
            val w = size.width.coerceAtLeast(1f)
            val h = size.height.coerceAtLeast(1f)
            if (bitmapGen >= 0) {
                drawIntoCanvas { composeCanvas ->
                    renderer.drawScene(
                        canvas = composeCanvas.nativeCanvas,
                        viewportW = w,
                        viewportH = h,
                        density = densityScale,
                        backgroundArgb = boardBgArgb,
                        camera = camera,
                        itemsById = itemsById,
                        order = order,
                        frames = frames,
                        overlay = overlay,
                        bitmaps = imageCoordinator,
                        onImageCacheMiss = { fileId ->
                            val path = latestResolvedPaths[fileId]
                            if (path != null && imageCoordinator.requestDecodeIfNeeded(fileId, path)) {
                                decodeTrigger.trySend(Unit)
                            }
                        },
                        reactions = reactions,
                        findHits = findHits,
                        findActiveIndex = findActiveIndex,
                        surfaceRaisedArgb = surfaceRaisedArgb,
                        separatorArgb = separatorArgb,
                        textPrimaryArgb = textPrimaryArgb,
                        textSecondaryArgb = textSecondaryArgb,
                        accentArgb = accentArgb,
                    )
                }
            }
        }

        // Inline Text Edit overlay positioned at scene bounds whenever Rust opens textEdit
        if (isEditable && textEdit != null && activeTextToken != null) {
            InlineBoardTextEditor(
                request = textEdit,
                token = activeTextToken,
                controller = textEditController,
                camera = camera,
                onCommit = onCommitTextEdit,
                onCancel = onCancelTextEdit,
            )
        }
    }
}

/**
 * Per-text-edit-session token capturing the immutable `elementId`, live `draft`, and shared `settled`
 * guard so EVERY exit path (Done chip, `ImeAction.Done`, focus loss, `onDispose`, outside tap,
 * Back, Close) commits or cancels at most ONCE and can NEVER save an old draft into a new element.
 */
class BoardTextEditToken(
    val elementId: String,
    initialText: String,
) {
    var draft: String = initialText
    var settled: Boolean = false
}

class BoardTextEditController {
    private var activeToken: BoardTextEditToken? = null

    fun tokenFor(request: BoardTextEditRequest?): BoardTextEditToken? {
        if (request == null) {
            activeToken = null
            return null
        }
        val current = activeToken
        if (current != null && current.elementId == request.elementId) {
            return current
        }
        val created = BoardTextEditToken(request.elementId, request.text)
        activeToken = created
        return created
    }

    fun activeToken(): BoardTextEditToken? = activeToken

    fun commitOnce(
        token: BoardTextEditToken,
        commit: (elementId: String, text: String) -> Unit,
    ): Boolean {
        if (token.settled) return false
        token.settled = true
        commit(token.elementId, token.draft)
        return true
    }

    fun cancelOnce(
        token: BoardTextEditToken,
        cancel: () -> Unit,
    ): Boolean {
        if (token.settled) return false
        token.settled = true
        cancel()
        return true
    }

    fun flushActive(commit: (elementId: String, text: String) -> Unit): Boolean {
        val token = activeToken ?: return false
        return commitOnce(token, commit)
    }
}

@Composable
private fun InlineBoardTextEditor(
    request: BoardTextEditRequest,
    token: BoardTextEditToken,
    controller: BoardTextEditController,
    camera: BoardCameraState,
    onCommit: (elementId: String, text: String) -> Unit,
    onCancel: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val densityObj = LocalDensity.current
    val density = densityObj.density
    var draft by remember(token) { mutableStateOf(token.draft) }
    var hadFocus by remember(token) { mutableStateOf(false) }
    val latestOnCommit by rememberUpdatedState(onCommit)
    val latestOnCancel by rememberUpdatedState(onCancel)
    val focusRequester = remember { FocusRequester() }

    fun commitOnce() {
        controller.commitOnce(token, latestOnCommit)
    }

    fun cancelOnce() {
        controller.cancelOnce(token, latestOnCancel)
    }

    LaunchedEffect(token) {
        runCatching { focusRequester.requestFocus() }
    }

    // If Rust replaces textEdit with another element before explicit commit/cancel, preserve draft
    // using the immutable `token` (captured elementId + draft) so it can NEVER leak into a new element.
    DisposableEffect(token) {
        onDispose {
            controller.commitOnce(token, latestOnCommit)
        }
    }

    val padXDp = 6.dp
    val padYDp = 4.dp
    val padXPx = with(densityObj) { padXDp.roundToPx() }
    val padYPx = with(densityObj) { padYDp.roundToPx() }
    val screenX = camera.sceneToScreenX(request.bounds.x).roundToInt() - padXPx
    val screenY = camera.sceneToScreenY(request.bounds.y).roundToInt() - padYPx
    val minWidthDp = ((request.bounds.width * camera.zoom) / density).coerceAtLeast(110.0).dp + padXDp * 2
    val minHeightDp = ((request.bounds.height * camera.zoom) / density).coerceAtLeast(36.0).dp + padYDp * 2
    val textPx = (request.fontSize * camera.zoom).toFloat().coerceIn(12f * density, 96f * density)
    // Convert scene pixels to fontScale-independent Sp so system font scaling never breaks canvas geometry
    val scaledSp = with(densityObj) { textPx.toSp() }
    val lineHeightSp = with(densityObj) { (textPx * 1.25f).toSp() }
    val rotationDeg = Math.toDegrees(request.angle).toFloat()
    val family = when (request.fontFamily.toInt()) {
        3, 8 -> FontFamily.Monospace
        1, 4 -> FontFamily.Serif
        else -> FontFamily.SansSerif
    }

    Column(
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.offset { IntOffset(screenX, screenY) },
    ) {
        Box(
            modifier = Modifier
                .graphicsLayer { rotationZ = rotationDeg }
                .defaultMinSize(minWidth = minWidthDp, minHeight = minHeightDp)
                .background(colors.surfaceOverlay.copy(alpha = 0.96f), RoundedCornerShape(ClarityRadius.r6.dp))
                .border(1.5.dp, colors.accent, RoundedCornerShape(ClarityRadius.r6.dp))
                .padding(horizontal = padXDp, vertical = padYDp),
        ) {
            BasicTextField(
                value = draft,
                onValueChange = {
                    draft = it
                    token.draft = it
                },
                textStyle = TextStyle(
                    color = colors.textPrimary,
                    fontSize = scaledSp,
                    lineHeight = lineHeightSp,
                    fontFamily = family,
                ),
                cursorBrush = SolidColor(colors.accent),
                keyboardOptions = ClarityProseKeyboardOptions.copy(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { commitOnce() }),
                modifier = Modifier
                    .focusRequester(focusRequester)
                    .onFocusChanged { focusState ->
                        if (focusState.isFocused) {
                            hadFocus = true
                        } else if (hadFocus) {
                            commitOnce()
                        }
                    }
                    .onPreviewKeyEvent { event ->
                        if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        when {
                            event.key == Key.Escape -> {
                                cancelOnce()
                                true
                            }
                            event.key == Key.Enter && event.isCtrlPressed -> {
                                commitOnce()
                                true
                            }
                            else -> false
                        }
                    },
            )
        }
        // Compact touch/soft-keyboard action strip (Done / Cancel)
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Done",
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textOnAccent,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.accent)
                    .clickable(onClick = ::commitOnce)
                    .padding(horizontal = 10.dp, vertical = 4.dp),
            )
            Text(
                text = ClarityStrings.signinCancel,
                style = type.badge.copy(fontWeight = FontWeight.Medium),
                color = colors.textPrimary,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.surfaceOverlay)
                    .border(1.dp, colors.separator, CircleShape)
                    .clickable(onClick = ::cancelOnce)
                    .padding(horizontal = 10.dp, vertical = 4.dp),
            )
        }
    }
}

internal data class PointerSnapshot(
    val id: Long,
    val device: BoardPointerDevice,
    val isEraser: Boolean = false,
    val x: Float,
    val y: Float,
    val pressure: Float = 0.5f,
    val pressed: Boolean,
    val previousPressed: Boolean = false,
    val isConsumed: Boolean = false,
    val uptimeMs: Long = 0L,
    val historical: List<Pair<Float, Float>> = emptyList(),
)

internal sealed interface BoardGestureAction {
    data class EmitSample(
        val phase: BoardPointerPhase,
        val device: BoardPointerDevice,
        val x: Float,
        val y: Float,
        val pressure: Float,
        val clickCount: Int = 1,
    ) : BoardGestureAction

    data class EmitMoveBatch(
        val device: BoardPointerDevice,
        val points: List<Pair<Float, Float>>,
        val pressure: Float,
    ) : BoardGestureAction

    data class PanCamera(val dx: Float, val dy: Float) : BoardGestureAction

    data class TransformCamera(
        val dx: Float,
        val dy: Float,
        val zoom: Float,
        val centroidX: Float,
        val centroidY: Float,
    ) : BoardGestureAction

    data class SetStylusEraserOverride(val active: Boolean) : BoardGestureAction

    data object CommitActiveTextEdit : BoardGestureAction
}

/**
 * Pure deterministic pointer gesture state machine for editable tablets:
 * - Stylus (`PEN` / `Eraser`) ALWAYS takes priority over `TOUCH`:
 *   - If palm lands FIRST, a subsequent `PEN` down promotes immediately (cancelling any touch stroke,
 *     ignoring all resting touches, never entering pinch/pan).
 *   - If palm STILL rests AFTER pen lifts, subsequent `PEN` strokes start immediately without
 *     waiting for the resting palm to lift.
 * - Tracks active drawing `pointerId`: when the primary drawing finger releases, immediately emits
 *   `UP` and ignores any still-resting 2nd finger (never hands stroke to resting finger).
 * - `TOUCH` strokes interrupted by a 2nd finger within `150 ms` emit exactly one `CANCEL` and
 *   transition to local pinch/pan (without committing active text); after `150 ms`, secondary touch
 *   is ignored.
 * - Transitioning 2-finger -> 1-finger pan re-anchors cleanly with zero camera jump.
 * - Exit, consumed release, or coroutine disposal ALWAYS emits at most one `CANCEL`.
 */
internal class BoardGestureStateMachine(
    private val densityScale: Float = 1f,
) {
    private data class ActiveStroke(
        val pointerId: Long,
        val device: BoardPointerDevice,
        val isEraser: Boolean,
        val downTimeMs: Long,
        var lastX: Float,
        var lastY: Float,
        var committedText: Boolean = false,
    )

    private data class ActiveTouchPan(
        var anchorPointerId: Long?,
        val anchorDevice: BoardPointerDevice,
        var lastX: Float,
        var lastY: Float,
        var wasMultiTouch: Boolean,
        val downTimeMs: Long,
        val downX: Float,
        val downY: Float,
        var movedBeyondSlop: Boolean = false,
    )

    private var stroke: ActiveStroke? = null
    private var touchPan: ActiveTouchPan? = null
    private val ignoredTouchIds = HashSet<Long>()
    private val previousPressedIds = HashSet<Long>()
    private var lastDownTimeMs: Long = 0L
    private var lastDownX: Float = 0f
    private var lastDownY: Float = 0f

    val isEditStrokeActive: Boolean get() = stroke != null
    val isLocalPanActive: Boolean get() = touchPan != null

    fun onPointerEvent(
        pointers: List<PointerSnapshot>,
        isExit: Boolean = false,
        zoom: Float = 1f,
        panX: Float = 0f,
        panY: Float = 0f,
        centroidX: Float = Float.NaN,
        centroidY: Float = Float.NaN,
        isEditable: Boolean = true,
        activeTool: BoardTool = BoardTool.DRAW,
        fingerDrawEnabled: Boolean = true,
        hasActiveTextEdit: Boolean = false,
    ): List<BoardGestureAction> {
        val actions = ArrayList<BoardGestureAction>(4)
        val pressed = pointers.filter { it.pressed }
        val pressedIds = HashSet<Long>(pressed.size).apply {
            for (p in pressed) add(p.id)
        }
        // Release any ignored touch IDs that have lifted
        ignoredTouchIds.retainAll(pressedIds)

        val eventTimeMs = pointers.firstOrNull()?.uptimeMs ?: 0L

        // 1. HIGHEST PRIORITY: Newly pressed Stylus/Eraser ALWAYS promotes to a PEN stroke,
        //    even if a palm TOUCH landed first or a TouchPan/Touch stroke is currently active.
        val newlyPressedPen = pressed.firstOrNull { p ->
            p.device == BoardPointerDevice.PEN &&
                !p.previousPressed &&
                p.id != stroke?.pointerId &&
                p.id !in previousPressedIds
        }
        if (newlyPressedPen != null) {
            // Cancel any in-flight TOUCH stroke cleanly once, or drop TouchPan
            val existing = stroke
            if (existing != null) {
                actions.add(
                    BoardGestureAction.EmitSample(
                        phase = BoardPointerPhase.CANCEL,
                        device = existing.device,
                        x = existing.lastX,
                        y = existing.lastY,
                        pressure = 0f,
                    ),
                )
                if (existing.isEraser) {
                    actions.add(BoardGestureAction.SetStylusEraserOverride(false))
                }
                stroke = null
            }
            touchPan = null
            // Ignore every currently resting TOUCH palm until it lifts
            for (p in pressed) {
                if (p.device == BoardPointerDevice.TOUCH) ignoredTouchIds.add(p.id)
            }
            startPointerFromIdle(
                pointer = newlyPressedPen,
                isEditable = isEditable,
                activeTool = activeTool,
                fingerDrawEnabled = fingerDrawEnabled,
                hasActiveTextEdit = hasActiveTextEdit,
                actions = actions,
            )
            updatePreviousPressed(pressedIds)
            return actions
        }

        // 2. Active edit stroke tracking by exact primary pointerId
        val active = stroke
        if (active != null) {
            if (active.device == BoardPointerDevice.PEN) {
                // Any touch pointer appearing during a PEN stroke is palm -> ignore until lift
                for (p in pressed) {
                    if (p.device == BoardPointerDevice.TOUCH) ignoredTouchIds.add(p.id)
                }
            }

            val primary = pointers.firstOrNull { it.id == active.pointerId }
            if (primary == null || !primary.pressed) {
                // Primary drawing pointer lifted or disappeared -> immediately terminate stroke!
                // NEVER hand the stroke to a resting 2nd finger.
                val endX = primary?.x ?: active.lastX
                val endY = primary?.y ?: active.lastY
                val aborted = isExit || (primary?.isConsumed == true)
                if (!aborted && active.device == BoardPointerDevice.TOUCH && hasActiveTextEdit && !active.committedText) {
                    actions.add(BoardGestureAction.CommitActiveTextEdit)
                }
                actions.add(
                    BoardGestureAction.EmitSample(
                        phase = if (aborted) BoardPointerPhase.CANCEL else BoardPointerPhase.UP,
                        device = active.device,
                        x = endX,
                        y = endY,
                        pressure = if (aborted) 0f else (primary?.pressure ?: 0f),
                    ),
                )
                if (active.isEraser) {
                    actions.add(BoardGestureAction.SetStylusEraserOverride(false))
                }
                stroke = null
                // Ignore any still-resting touch fingers until they lift so they cannot hijack into a new stroke
                for (p in pressed) {
                    if (p.device == BoardPointerDevice.TOUCH) ignoredTouchIds.add(p.id)
                }
                updatePreviousPressed(pressedIds)
                return actions
            }

            // For TOUCH strokes, check for a 2nd non-ignored touch finger within the 150 ms pinch window
            if (active.device == BoardPointerDevice.TOUCH) {
                val activeTouches = pressed.filter {
                    it.device == BoardPointerDevice.TOUCH && it.id !in ignoredTouchIds
                }
                if (activeTouches.size >= 2) {
                    val elapsed = (primary.uptimeMs - active.downTimeMs).coerceAtLeast(0L)
                    if (elapsed <= PINCH_OVERRIDE_WINDOW_MS) {
                        actions.add(
                            BoardGestureAction.EmitSample(
                                phase = BoardPointerPhase.CANCEL,
                                device = active.device,
                                x = active.lastX,
                                y = active.lastY,
                                pressure = 0f,
                            ),
                        )
                        stroke = null
                        touchPan = ActiveTouchPan(
                            anchorPointerId = null,
                            anchorDevice = BoardPointerDevice.TOUCH,
                            lastX = primary.x,
                            lastY = primary.y,
                            wasMultiTouch = true,
                            downTimeMs = active.downTimeMs,
                            downX = active.lastX,
                            downY = active.lastY,
                            movedBeyondSlop = true,
                        )
                        actions.add(
                            BoardGestureAction.TransformCamera(
                                dx = panX,
                                dy = panY,
                                zoom = zoom,
                                centroidX = centroidX,
                                centroidY = centroidY,
                            ),
                        )
                        updatePreviousPressed(pressedIds)
                        return actions
                    } else {
                        // Past 150 ms deliberate finger draw -> permanently ignore resting 2nd fingers until lift
                        for (t in activeTouches) {
                            if (t.id != active.pointerId) ignoredTouchIds.add(t.id)
                        }
                    }
                }
                // Deliberate finger stroke past 150 ms commits active text once
                if (hasActiveTextEdit && !active.committedText &&
                    (primary.uptimeMs - active.downTimeMs) > PINCH_OVERRIDE_WINDOW_MS
                ) {
                    active.committedText = true
                    actions.add(BoardGestureAction.CommitActiveTextEdit)
                }
            }

            // Primary pointer still pressed -> emit MOVE batch (historical + current)
            active.lastX = primary.x
            active.lastY = primary.y
            val pts = ArrayList<Pair<Float, Float>>(primary.historical.size + 1)
            for (h in primary.historical) pts.add(h)
            pts.add(primary.x to primary.y)
            actions.add(
                BoardGestureAction.EmitMoveBatch(
                    device = active.device,
                    points = pts,
                    pressure = primary.pressure,
                ),
            )
            updatePreviousPressed(pressedIds)
            return actions
        }

        // 3. Active local Pan (HAND tool with Stylus/Mouse/Touch, fingerDraw=false, or 2-finger pinch/pan)
        val pan = touchPan
        if (pan != null) {
            if (pan.anchorDevice != BoardPointerDevice.TOUCH) {
                // Single-pointer HAND pan with Stylus or Mouse: follow anchorPointerId directly
                // (ignoring any resting palm touches).
                if (pan.anchorDevice == BoardPointerDevice.PEN) {
                    for (p in pressed) {
                        if (p.device == BoardPointerDevice.TOUCH) ignoredTouchIds.add(p.id)
                    }
                }
                val anchor = pressed.firstOrNull { it.id == pan.anchorPointerId }
                if (anchor != null) {
                    val dx = anchor.x - pan.lastX
                    val dy = anchor.y - pan.lastY
                    pan.lastX = anchor.x
                    pan.lastY = anchor.y
                    if (hypot((anchor.x - pan.downX).toDouble(), (anchor.y - pan.downY).toDouble()) > 16.0 * densityScale) {
                        pan.movedBeyondSlop = true
                    }
                    if (dx != 0f || dy != 0f) {
                        actions.add(BoardGestureAction.PanCamera(dx, dy))
                    }
                } else {
                    touchPan = null
                    val wasCleanSingleTap = !pan.movedBeyondSlop &&
                        !isExit &&
                        (eventTimeMs - pan.downTimeMs) <= 350L
                    if (hasActiveTextEdit && wasCleanSingleTap) {
                        actions.add(BoardGestureAction.CommitActiveTextEdit)
                    }
                    actions.add(
                        BoardGestureAction.EmitSample(
                            phase = BoardPointerPhase.HOVER,
                            device = pan.anchorDevice,
                            x = pan.lastX,
                            y = pan.lastY,
                            pressure = 0f,
                        ),
                    )
                }
                updatePreviousPressed(pressedIds)
                return actions
            }

            val activeTouches = pressed.filter {
                it.device == BoardPointerDevice.TOUCH && it.id !in ignoredTouchIds
            }
            when {
                activeTouches.size >= 2 -> {
                    pan.wasMultiTouch = true
                    pan.movedBeyondSlop = true
                    pan.anchorPointerId = null
                    actions.add(
                        BoardGestureAction.TransformCamera(
                            dx = panX,
                            dy = panY,
                            zoom = zoom,
                            centroidX = centroidX,
                            centroidY = centroidY,
                        ),
                    )
                }
                activeTouches.size == 1 -> {
                    val single = activeTouches.first()
                    if (pan.anchorPointerId != single.id) {
                        // Re-anchor cleanly on 2-finger -> 1-finger transition with ZERO camera jump
                        pan.anchorPointerId = single.id
                        pan.lastX = single.x
                        pan.lastY = single.y
                    } else {
                        val dx = single.x - pan.lastX
                        val dy = single.y - pan.lastY
                        pan.lastX = single.x
                        pan.lastY = single.y
                        if (hypot((single.x - pan.downX).toDouble(), (single.y - pan.downY).toDouble()) > 16.0 * densityScale) {
                            pan.movedBeyondSlop = true
                        }
                        if (dx != 0f || dy != 0f) {
                            actions.add(BoardGestureAction.PanCamera(dx, dy))
                        }
                    }
                }
                else -> {
                    touchPan = null
                    val wasCleanSingleTap = !pan.wasMultiTouch &&
                        !pan.movedBeyondSlop &&
                        !isExit &&
                        (eventTimeMs - pan.downTimeMs) <= 350L
                    if (hasActiveTextEdit && wasCleanSingleTap) {
                        actions.add(BoardGestureAction.CommitActiveTextEdit)
                    }
                    // Sync updated local zoom to Rust once after pinch/pan settles
                    actions.add(
                        BoardGestureAction.EmitSample(
                            phase = BoardPointerPhase.HOVER,
                            device = BoardPointerDevice.TOUCH,
                            x = pan.lastX,
                            y = pan.lastY,
                            pressure = 0f,
                        ),
                    )
                }
            }
            updatePreviousPressed(pressedIds)
            return actions
        }

        // 4. Idle state: inspect newly pressed non-ignored pointers (never treat held pointers as new presses)
        val eligibleNew = pressed.filter { p ->
            !p.previousPressed &&
                p.id !in previousPressedIds &&
                (p.device != BoardPointerDevice.TOUCH || p.id !in ignoredTouchIds)
        }
        if (eligibleNew.isEmpty()) {
            updatePreviousPressed(pressedIds)
            return actions
        }

        val activeTouches = pressed.filter {
            it.device == BoardPointerDevice.TOUCH && it.id !in ignoredTouchIds
        }
        val nonTouchNew = eligibleNew.firstOrNull { it.device != BoardPointerDevice.TOUCH }
        if (nonTouchNew != null) {
            if (nonTouchNew.device == BoardPointerDevice.PEN) {
                for (p in pressed) {
                    if (p.device == BoardPointerDevice.TOUCH) ignoredTouchIds.add(p.id)
                }
            }
            startPointerFromIdle(
                pointer = nonTouchNew,
                isEditable = isEditable,
                activeTool = activeTool,
                fingerDrawEnabled = fingerDrawEnabled,
                hasActiveTextEdit = hasActiveTextEdit,
                actions = actions,
            )
        } else if (activeTouches.size >= 2) {
            // Simultaneous 2-finger down starts pinch/pan directly (never emits DOWN or text commit)
            val first = activeTouches.first()
            touchPan = ActiveTouchPan(
                anchorPointerId = null,
                anchorDevice = BoardPointerDevice.TOUCH,
                lastX = first.x,
                lastY = first.y,
                wasMultiTouch = true,
                downTimeMs = first.uptimeMs,
                downX = first.x,
                downY = first.y,
                movedBeyondSlop = true,
            )
            actions.add(
                BoardGestureAction.TransformCamera(
                    dx = panX,
                    dy = panY,
                    zoom = zoom,
                    centroidX = centroidX,
                    centroidY = centroidY,
                ),
            )
        } else {
            val single = eligibleNew.first()
            startPointerFromIdle(
                pointer = single,
                isEditable = isEditable,
                activeTool = activeTool,
                fingerDrawEnabled = fingerDrawEnabled,
                hasActiveTextEdit = hasActiveTextEdit,
                actions = actions,
            )
        }

        updatePreviousPressed(pressedIds)
        return actions
    }

    private fun startPointerFromIdle(
        pointer: PointerSnapshot,
        isEditable: Boolean,
        activeTool: BoardTool,
        fingerDrawEnabled: Boolean,
        hasActiveTextEdit: Boolean,
        actions: MutableList<BoardGestureAction>,
    ) {
        val nowMs = pointer.uptimeMs
        val isDoubleClick = (nowMs - lastDownTimeMs) <= 320L &&
            hypot((pointer.x - lastDownX).toDouble(), (pointer.y - lastDownY).toDouble()) <= (24.0 * densityScale)
        lastDownTimeMs = nowMs
        lastDownX = pointer.x
        lastDownY = pointer.y

        val effectiveTool = if (pointer.isEraser) BoardTool.ERASER else activeTool
        val handPanOnly = effectiveTool == BoardTool.HAND ||
            (pointer.device == BoardPointerDevice.TOUCH && !fingerDrawEnabled)

        if (!handPanOnly && isEditable) {
            if (pointer.isEraser) {
                actions.add(BoardGestureAction.SetStylusEraserOverride(true))
            }
            // PEN / MOUSE always commit active text immediately on outside press.
            // TOUCH commits BEFORE DOWN when DOWN itself would open/replace a text edit
            // (TEXT tool or SELECT double-tap), and otherwise defers commit so pinch/palm never commits.
            val willReplaceTextOnDown = effectiveTool == BoardTool.TEXT ||
                (effectiveTool == BoardTool.SELECT && isDoubleClick)
            var committed = false
            if (hasActiveTextEdit && (pointer.device != BoardPointerDevice.TOUCH || willReplaceTextOnDown)) {
                actions.add(BoardGestureAction.CommitActiveTextEdit)
                committed = true
            }
            stroke = ActiveStroke(
                pointerId = pointer.id,
                device = pointer.device,
                isEraser = pointer.isEraser,
                downTimeMs = nowMs,
                lastX = pointer.x,
                lastY = pointer.y,
                committedText = committed,
            )
            actions.add(
                BoardGestureAction.EmitSample(
                    phase = BoardPointerPhase.DOWN,
                    device = pointer.device,
                    x = pointer.x,
                    y = pointer.y,
                    pressure = pointer.pressure,
                    clickCount = if (isDoubleClick) 2 else 1,
                ),
            )
        } else {
            touchPan = ActiveTouchPan(
                anchorPointerId = pointer.id,
                anchorDevice = pointer.device,
                lastX = pointer.x,
                lastY = pointer.y,
                wasMultiTouch = false,
                downTimeMs = nowMs,
                downX = pointer.x,
                downY = pointer.y,
            )
        }
    }

    private fun updatePreviousPressed(pressedIds: Set<Long>) {
        previousPressedIds.clear()
        previousPressedIds.addAll(pressedIds)
    }

    fun onCoroutineCancelled(): List<BoardGestureAction> {
        val active = stroke ?: return emptyList()
        stroke = null
        touchPan = null
        val actions = ArrayList<BoardGestureAction>(2)
        actions.add(
            BoardGestureAction.EmitSample(
                phase = BoardPointerPhase.CANCEL,
                device = active.device,
                x = active.lastX,
                y = active.lastY,
                pressure = 0f,
            ),
        )
        if (active.isEraser) {
            actions.add(BoardGestureAction.SetStylusEraserOverride(false))
        }
        return actions
    }

    companion object {
        const val PINCH_OVERRIDE_WINDOW_MS: Long = 150L
    }
}

private class BoardNativeRenderer(
    private val decodedCache: LruCache<DecodedItemKey, List<AkdlOp>>,
    private val tileCache: LruCache<TilePatternKey, CachedTileShader>,
) {
    private val path = Path()
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val tileFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val imagePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val overlayFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val overlayStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val overlayTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val tileMatrix = Matrix()
    private val srcRect = Rect()
    private val dstRectF = RectF()
    private val overlayPath = Path()
    private val placeholderDashEffect = DashPathEffect(floatArrayOf(6f, 4f), 0f)
    private var cachedSnapDashDensity: Float = -1f
    private var cachedSnapDashEffect: DashPathEffect? = null

    private fun snapDashEffect(density: Float): DashPathEffect {
        val existing = cachedSnapDashEffect
        if (existing != null && cachedSnapDashDensity == density) return existing
        val created = DashPathEffect(floatArrayOf(5f * density, 4f * density), 0f)
        cachedSnapDashDensity = density
        cachedSnapDashEffect = created
        return created
    }

    fun drawScene(
        canvas: AndroidCanvas,
        viewportW: Float,
        viewportH: Float,
        density: Float,
        backgroundArgb: Int,
        camera: BoardCameraState,
        itemsById: Map<String, BoardDrawItem>,
        order: List<String>,
        frames: List<BoardFrameInfo>,
        overlay: BoardOverlay?,
        bitmaps: BoardImageDecodeCoordinator<Bitmap>,
        onImageCacheMiss: (String) -> Unit,
        reactions: List<BoardFloatingReaction>,
        findHits: List<BoardSearchHit> = emptyList(),
        findActiveIndex: Int = -1,
        surfaceRaisedArgb: Int,
        separatorArgb: Int,
        textPrimaryArgb: Int,
        textSecondaryArgb: Int,
        accentArgb: Int,
    ) {
        // 1. Bounded background fill (never call drawColor, which overwrites sibling Compose headers!)
        overlayFillPaint.color = backgroundArgb
        canvas.drawRect(0f, 0f, viewportW, viewportH, overlayFillPaint)

        // 2. Subtle reference dot grid (uses overlay.gridSpacing when explicitly enabled, else calm 24-unit dots)
        val gridSpacing = overlay?.gridSpacing?.takeIf { it > 0.0 } ?: 24.0
        drawSubtleDotGrid(
            canvas = canvas,
            viewportW = viewportW,
            viewportH = viewportH,
            camera = camera,
            backgroundArgb = backgroundArgb,
            spacingScene = gridSpacing,
            prominent = overlay?.gridSpacing != null,
        )

        // 3. World-space retained items (frustum culled, Base then Lifted in z-order)
        val visibleRect = camera.visibleSceneRect(viewportW, viewportH)
        val cullMargin = 24.0 / camera.zoom.coerceAtLeast(0.1)
        val orderedIds = if (order.isNotEmpty()) order else itemsById.keys.toList()

        // Board-aware placeholder colors so placeholders on a light board stay light even in Dark app chrome
        val isLightBoard = isLightArgb(backgroundArgb)
        val placeholderBgArgb = if (isLightBoard) 0xFFF1F3F6.toInt() else surfaceRaisedArgb
        val placeholderBorderArgb = if (isLightBoard) 0xFFCBD5E1.toInt() else separatorArgb
        val placeholderTextArgb = if (isLightBoard) 0xFF475569.toInt() else textSecondaryArgb

        canvas.save()
        canvas.clipRect(0f, 0f, viewportW, viewportH)
        canvas.translate(camera.offsetX.toFloat(), camera.offsetY.toFloat())
        canvas.scale(camera.zoom.toFloat(), camera.zoom.toFloat())

        for (layer in arrayOf(BoardLayer.BASE, BoardLayer.LIFTED)) {
            for (id in orderedIds) {
                val item = itemsById[id] ?: continue
                if (item.layer != layer) continue
                if (!intersectsRect(item.bounds, visibleRect, cullMargin)) continue
                drawItem(
                    canvas = canvas,
                    item = item,
                    cameraZoom = camera.zoom,
                    bitmaps = bitmaps,
                    onImageCacheMiss = onImageCacheMiss,
                    surfaceRaisedArgb = placeholderBgArgb,
                    separatorArgb = placeholderBorderArgb,
                    textSecondaryArgb = placeholderTextArgb,
                )
            }
        }
        canvas.restore()

        // 4. Constant screen-size overlays (editing chrome + collaborative presence)
        // Compute selection/marquee/binding contrast accent from BOARD luminance (never app Dark Mode!)
        val boardAccentArgb = boardOverlayAccentArgb(backgroundArgb)

        overlay?.bindingHalo?.let { halo ->
            drawBindingHalo(canvas, halo, camera, density, boardAccentArgb)
        }

        overlay?.snapGuides?.takeIf { it.isNotEmpty() }?.let { guides ->
            drawSnapGuides(canvas, guides, camera, density)
        }

        overlay?.marquee?.let { marquee ->
            drawMarquee(canvas, marquee, camera, density, boardAccentArgb)
        }

        overlay?.selectionBox?.let { selBox ->
            drawSelectionBox(canvas, selBox, camera, density, boardAccentArgb)
        }

        if (findHits.isNotEmpty()) {
            drawFindHits(canvas, findHits, findActiveIndex, camera, density)
        }

        overlay?.eraserTrail?.takeIf { it.size >= 2 }?.let { trail ->
            drawEraserTrail(canvas, trail, camera, density)
        }

        val frameLabels = overlay?.frameLabels?.takeIf { it.isNotEmpty() } ?: frames
        drawFrameLabels(
            canvas = canvas,
            frames = frameLabels,
            camera = camera,
            density = density,
            viewportW = viewportW,
            viewportH = viewportH,
            backgroundArgb = backgroundArgb,
        )

        overlay?.laserTrails?.forEach { trail ->
            drawLaserTrail(canvas, trail.color, trail.points, camera, density)
        }

        overlay?.cursors?.forEach { cursor ->
            drawCollaboratorCursor(
                canvas = canvas,
                name = cursor.displayName,
                colorHex = cursor.color,
                sceneX = cursor.x,
                sceneY = cursor.y,
                isFollowed = cursor.isFollowed,
                camera = camera,
                density = density,
                accentArgb = accentArgb,
            )
        }

        if (reactions.isNotEmpty()) {
            drawFloatingReactions(
                canvas = canvas,
                reactions = reactions,
                camera = camera,
                density = density,
                surfaceRaisedArgb = placeholderBgArgb,
                separatorArgb = placeholderBorderArgb,
                textPrimaryArgb = if (isLightBoard) 0xFF1A1D21.toInt() else textPrimaryArgb,
            )
        }
    }

    private fun drawSubtleDotGrid(
        canvas: AndroidCanvas,
        viewportW: Float,
        viewportH: Float,
        camera: BoardCameraState,
        backgroundArgb: Int,
        spacingScene: Double = 24.0,
        prominent: Boolean = false,
    ) {
        val spacingPx = spacingScene * camera.zoom
        if (spacingPx < 12.0 || spacingPx > 160.0) return
        val visible = camera.visibleSceneRect(viewportW, viewportH)
        val startX = floor(visible.x / spacingScene) * spacingScene
        val endX = ceil((visible.x + visible.width) / spacingScene) * spacingScene
        val startY = floor(visible.y / spacingScene) * spacingScene
        val endY = ceil((visible.y + visible.height) / spacingScene) * spacingScene
        // Avoid excessive dot loops if zoomed far out
        val cols = ((endX - startX) / spacingScene).toInt()
        val rows = ((endY - startY) / spacingScene).toInt()
        if (cols <= 0 || rows <= 0 || cols * rows > 3600) return

        val isLightBg = isLightArgb(backgroundArgb)
        overlayFillPaint.color = when {
            prominent && isLightBg -> 0x2E000000
            prominent -> 0x33FFFFFF
            isLightBg -> 0x1A000000
            else -> 0x1EFFFFFF
        }
        val radius = (if (prominent) 1.4f else 1.1f) * camera.zoom.toFloat().coerceIn(0.6f, 1.5f)
        var y = startY
        while (y <= endY) {
            val sy = camera.sceneToScreenY(y)
            var x = startX
            while (x <= endX) {
                val sx = camera.sceneToScreenX(x)
                canvas.drawCircle(sx, sy, radius, overlayFillPaint)
                x += spacingScene
            }
            y += spacingScene
        }
    }

    private fun drawBindingHalo(
        canvas: AndroidCanvas,
        halo: BoardRect,
        camera: BoardCameraState,
        density: Float,
        accentArgb: Int,
    ) {
        val left = camera.sceneToScreenX(halo.x) - 4f * density
        val top = camera.sceneToScreenY(halo.y) - 4f * density
        val right = camera.sceneToScreenX(halo.x + halo.width) + 4f * density
        val bottom = camera.sceneToScreenY(halo.y + halo.height) + 4f * density
        dstRectF.set(left, top, right, bottom)
        overlayStrokePaint.color = (accentArgb and 0x00FFFFFF) or 0x66000000
        overlayStrokePaint.strokeWidth = 4f * density
        overlayStrokePaint.pathEffect = null
        canvas.drawRoundRect(dstRectF, 8f * density, 8f * density, overlayStrokePaint)
    }

    private fun drawMarquee(
        canvas: AndroidCanvas,
        marquee: BoardRect,
        camera: BoardCameraState,
        density: Float,
        accentArgb: Int,
    ) {
        val left = camera.sceneToScreenX(marquee.x)
        val top = camera.sceneToScreenY(marquee.y)
        val right = camera.sceneToScreenX(marquee.x + marquee.width)
        val bottom = camera.sceneToScreenY(marquee.y + marquee.height)
        dstRectF.set(min(left, right), min(top, bottom), max(left, right), max(top, bottom))
        overlayFillPaint.color = (accentArgb and 0x00FFFFFF) or 0x1F000000
        canvas.drawRect(dstRectF, overlayFillPaint)
        overlayStrokePaint.color = accentArgb
        overlayStrokePaint.strokeWidth = 1.5f * density
        overlayStrokePaint.pathEffect = null
        canvas.drawRect(dstRectF, overlayStrokePaint)
    }

    /**
     * Draws Find on Canvas highlights: crisp amber `#CE630B` (`>= 3.8:1` on light canvas) ring on
     * the active hit and subtle translucent amber outline on other hits (`WP-COLLAB-4b`).
     */
    private fun drawFindHits(
        canvas: AndroidCanvas,
        hits: List<BoardSearchHit>,
        activeIndex: Int,
        camera: BoardCameraState,
        density: Float,
    ) {
        val amberArgb = 0xFFCE630B.toInt()
        for (i in hits.indices) {
            val hit = hits[i]
            val isActive = i == activeIndex
            val pad = (if (isActive) 6f else 4f) * density
            val left = camera.sceneToScreenX(hit.bounds.x) - pad
            val top = camera.sceneToScreenY(hit.bounds.y) - pad
            val right = camera.sceneToScreenX(hit.bounds.x + hit.bounds.width) + pad
            val bottom = camera.sceneToScreenY(hit.bounds.y + hit.bounds.height) + pad
            dstRectF.set(left, top, right, bottom)
            val corner = 8f * density
            if (isActive) {
                overlayFillPaint.color = (amberArgb and 0x00FFFFFF) or 0x29000000
                canvas.drawRoundRect(dstRectF, corner, corner, overlayFillPaint)
                overlayStrokePaint.color = amberArgb
                overlayStrokePaint.strokeWidth = 2.5f * density
            } else {
                overlayStrokePaint.color = (amberArgb and 0x00FFFFFF) or 0x73000000
                overlayStrokePaint.strokeWidth = 1.5f * density
            }
            overlayStrokePaint.strokeCap = Paint.Cap.BUTT
            overlayStrokePaint.pathEffect = null
            canvas.drawRoundRect(dstRectF, corner, corner, overlayStrokePaint)
        }
    }

    private fun drawSnapGuides(
        canvas: AndroidCanvas,
        guides: List<BoardSnapGuide>,
        camera: BoardCameraState,
        density: Float,
    ) {
        overlayStrokePaint.color = 0xFFE11D48.toInt()
        overlayStrokePaint.strokeWidth = 1.25f * density
        overlayStrokePaint.strokeCap = Paint.Cap.BUTT
        overlayStrokePaint.pathEffect = snapDashEffect(density)
        for (guide in guides) {
            canvas.drawLine(
                camera.sceneToScreenX(guide.start.x),
                camera.sceneToScreenY(guide.start.y),
                camera.sceneToScreenX(guide.end.x),
                camera.sceneToScreenY(guide.end.y),
                overlayStrokePaint,
            )
        }
        overlayStrokePaint.pathEffect = null
    }

    private fun drawEraserTrail(
        canvas: AndroidCanvas,
        points: List<BoardPoint>,
        camera: BoardCameraState,
        density: Float,
    ) {
        overlayPath.reset()
        overlayPath.moveTo(camera.sceneToScreenX(points[0].x), camera.sceneToScreenY(points[0].y))
        for (i in 1 until points.size) {
            overlayPath.lineTo(camera.sceneToScreenX(points[i].x), camera.sceneToScreenY(points[i].y))
        }
        overlayStrokePaint.color = 0x66D92D20
        overlayStrokePaint.strokeWidth = 10f * density
        overlayStrokePaint.strokeCap = Paint.Cap.ROUND
        overlayStrokePaint.strokeJoin = Paint.Join.ROUND
        overlayStrokePaint.pathEffect = null
        canvas.drawPath(overlayPath, overlayStrokePaint)
        overlayStrokePaint.strokeCap = Paint.Cap.BUTT
    }

    private fun drawSelectionBox(
        canvas: AndroidCanvas,
        box: BoardSelectionBox,
        camera: BoardCameraState,
        density: Float,
        accentArgb: Int,
    ) {
        val left = camera.sceneToScreenX(box.bounds.x)
        val top = camera.sceneToScreenY(box.bounds.y)
        val right = camera.sceneToScreenX(box.bounds.x + box.bounds.width)
        val bottom = camera.sceneToScreenY(box.bounds.y + box.bounds.height)
        val cx = (left + right) * 0.5f
        val cy = (top + bottom) * 0.5f

        canvas.save()
        if (box.angle != 0.0) {
            canvas.rotate((box.angle * 180.0 / PI).toFloat(), cx, cy)
        }
        dstRectF.set(left, top, right, bottom)
        overlayStrokePaint.color = accentArgb
        overlayStrokePaint.strokeWidth = 1.5f * density
        overlayStrokePaint.strokeCap = Paint.Cap.BUTT
        overlayStrokePaint.strokeJoin = Paint.Join.MITER
        overlayStrokePaint.pathEffect = null
        canvas.drawRect(dstRectF, overlayStrokePaint)
        canvas.restore()

        // Stem connecting North edge handle to Rotate handle
        val north = box.handles.firstOrNull { it.kind == BoardHandleKind.NORTH }
        val rotate = box.handles.firstOrNull { it.kind == BoardHandleKind.ROTATE }
        if (north != null && rotate != null) {
            overlayStrokePaint.color = accentArgb
            overlayStrokePaint.strokeWidth = 1.25f * density
            canvas.drawLine(
                camera.sceneToScreenX(north.position.x),
                camera.sceneToScreenY(north.position.y),
                camera.sceneToScreenX(rotate.position.x),
                camera.sceneToScreenY(rotate.position.y),
                overlayStrokePaint,
            )
        }

        // Constant screen-size resize & rotation handles
        val halfHandle = 4.2f * density
        for (handle in box.handles) {
            val hx = camera.sceneToScreenX(handle.position.x)
            val hy = camera.sceneToScreenY(handle.position.y)
            overlayFillPaint.color = AndroidColor.WHITE
            overlayStrokePaint.color = accentArgb
            overlayStrokePaint.strokeWidth = 1.5f * density
            when (handle.kind) {
                BoardHandleKind.ROTATE,
                BoardHandleKind.START,
                BoardHandleKind.END,
                -> {
                    canvas.drawCircle(hx, hy, halfHandle, overlayFillPaint)
                    canvas.drawCircle(hx, hy, halfHandle, overlayStrokePaint)
                }
                else -> {
                    dstRectF.set(hx - halfHandle, hy - halfHandle, hx + halfHandle, hy + halfHandle)
                    canvas.drawRoundRect(dstRectF, 2f * density, 2f * density, overlayFillPaint)
                    canvas.drawRoundRect(dstRectF, 2f * density, 2f * density, overlayStrokePaint)
                }
            }
        }
    }

    private fun drawItem(
        canvas: AndroidCanvas,
        item: BoardDrawItem,
        cameraZoom: Double,
        bitmaps: BoardImageDecodeCoordinator<Bitmap>,
        onImageCacheMiss: (String) -> Unit,
        surfaceRaisedArgb: Int,
        separatorArgb: Int,
        textSecondaryArgb: Int,
    ) {
        val ops = getOrDecodeOps(item)
        if (ops.isEmpty()) return

        val opacityByte = (item.opacity.coerceIn(0.0, 1.0) * 255.0).roundToInt()
        if (opacityByte <= 0) return

        val savedState = canvas.save()
        try {
            // Apply clip in scene coordinates before local translation & rotation (BOARD-VIEWER.md)
            item.clip?.let { clip ->
                canvas.clipRect(
                    clip.x.toFloat(),
                    clip.y.toFloat(),
                    (clip.x + clip.width).toFloat(),
                    (clip.y + clip.height).toFloat(),
                )
            }

            canvas.translate(item.x.toFloat(), item.y.toFloat())
            if (item.angle != 0.0) {
                val deg = (item.angle * 180.0 / PI).toFloat()
                canvas.rotate(deg, (item.width * 0.5).toFloat(), (item.height * 0.5).toFloat())
            }

            if (opacityByte < 255) {
                val pad = 40f
                canvas.saveLayerAlpha(
                    -pad,
                    -pad,
                    item.width.toFloat() + pad,
                    item.height.toFloat() + pad,
                    opacityByte,
                )
            }

            path.reset()
            for (op in ops) {
                when (op) {
                    is AkdlOp.PathBegin -> {
                        path.reset()
                        path.fillType = if (op.fillRule == AkdlDecoder.FILL_EVEN_ODD) {
                            Path.FillType.EVEN_ODD
                        } else {
                            Path.FillType.WINDING
                        }
                    }
                    is AkdlOp.Move -> path.moveTo(op.x.toFloat(), op.y.toFloat())
                    is AkdlOp.Line -> path.lineTo(op.x.toFloat(), op.y.toFloat())
                    is AkdlOp.Quad -> path.quadTo(
                        op.cx.toFloat(),
                        op.cy.toFloat(),
                        op.x.toFloat(),
                        op.y.toFloat(),
                    )
                    is AkdlOp.Cubic -> path.cubicTo(
                        op.c1x.toFloat(),
                        op.c1y.toFloat(),
                        op.c2x.toFloat(),
                        op.c2y.toFloat(),
                        op.x.toFloat(),
                        op.y.toFloat(),
                    )
                    AkdlOp.Close -> path.close()
                    is AkdlOp.Fill -> {
                        fillPaint.shader = null
                        fillPaint.color = op.argb
                        canvas.drawPath(path, fillPaint)
                    }
                    is AkdlOp.TileFill -> {
                        drawTileFill(canvas, path, op, cameraZoom)
                    }
                    is AkdlOp.Stroke -> {
                        strokePaint.color = op.argb
                        strokePaint.strokeWidth = op.width.toFloat()
                        strokePaint.strokeCap = when (op.cap) {
                            AkdlDecoder.CAP_ROUND -> Paint.Cap.ROUND
                            AkdlDecoder.CAP_SQUARE -> Paint.Cap.SQUARE
                            else -> Paint.Cap.BUTT
                        }
                        strokePaint.strokeJoin = when (op.join) {
                            AkdlDecoder.JOIN_ROUND -> Paint.Join.ROUND
                            AkdlDecoder.JOIN_BEVEL -> Paint.Join.BEVEL
                            else -> Paint.Join.MITER
                        }
                        strokePaint.pathEffect = if (op.dashes.size >= 2) {
                            val intervals = FloatArray(op.dashes.size) { i ->
                                op.dashes[i].toFloat().coerceAtLeast(0.5f)
                            }
                            DashPathEffect(intervals, op.phase.toFloat())
                        } else if (op.dashes.size == 1) {
                            val d = op.dashes[0].toFloat().coerceAtLeast(0.5f)
                            DashPathEffect(floatArrayOf(d, d), op.phase.toFloat())
                        } else {
                            null
                        }
                        canvas.drawPath(path, strokePaint)
                    }
                    is AkdlOp.TextLine -> {
                        textPaint.color = op.argb
                        textPaint.textSize = op.size.toFloat()
                        textPaint.typeface = mapExcalidrawFont(op.fontId)
                        textPaint.textAlign = resolveTextLinePaintAlign(op.align)
                        // Rust `Op::TextLine.x` is already the text anchor (0 left, w/2 center, w right)
                        // and Android `Paint.Align` anchors directly on `drawX`.
                        canvas.drawText(op.text, resolveTextLineDrawX(op), op.baseline.toFloat(), textPaint)
                    }
                    is AkdlOp.Image -> {
                        val bmp = bitmaps.get(op.fileId)
                        if (bmp == null) {
                            onImageCacheMiss(op.fileId)
                        }
                        drawImageOp(
                            canvas = canvas,
                            op = op,
                            bitmap = bmp,
                            surfaceRaisedArgb = surfaceRaisedArgb,
                            separatorArgb = separatorArgb,
                            textSecondaryArgb = textSecondaryArgb,
                        )
                    }
                    is AkdlOp.Placeholder -> {
                        drawPlaceholderOp(
                            canvas = canvas,
                            kind = op.kind,
                            rect = op.rect,
                            label = op.label,
                            surfaceRaisedArgb = surfaceRaisedArgb,
                            separatorArgb = separatorArgb,
                            textSecondaryArgb = textSecondaryArgb,
                        )
                    }
                }
            }
        } finally {
            canvas.restoreToCount(savedState)
        }
    }

    /**
     * Renders AKDL v2 `TILE_FILL` using a native clipped Android `BitmapShader`
     * (`TileMode.REPEAT`) with `Matrix` rotation around the draw item's local origin.
     * Never loops over world extent.
     */
    private fun drawTileFill(
        canvas: AndroidCanvas,
        outlinePath: Path,
        tile: AkdlOp.TileFill,
        cameraZoom: Double,
    ) {
        val desiredPx = (tile.size * cameraZoom.coerceIn(0.5, 4.0) * 2.0)
            .roundToInt()
            .coerceIn(16, 192)
        // Quantize tilePx to powers/steps of 16 so smooth pinch-zoom hits the shader cache
        val quantizedPx = ((desiredPx + 15) / 16 * 16).coerceIn(16, 192)
        val key = TilePatternKey(
            argb = tile.argb,
            sizeBits = tile.size.toBits(),
            widthBits = tile.width.toBits(),
            edgeYBits = tile.edgeY.toBits(),
            middleYBits = tile.middleY.toBits(),
            zigzag = tile.zigzag,
            tilePx = quantizedPx,
        )
        val cached = tileCache.get(key) ?: buildTileShader(tile, quantizedPx).also {
            tileCache.put(key, it)
        }

        val invScale = 1f / cached.scale
        tileMatrix.reset()
        tileMatrix.setScale(invScale, invScale)
        if (tile.angleRad != 0.0) {
            tileMatrix.postRotate((tile.angleRad * 180.0 / PI).toFloat())
        }
        cached.shader.setLocalMatrix(tileMatrix)
        tileFillPaint.shader = cached.shader
        tileFillPaint.alpha = 255
        canvas.drawPath(outlinePath, tileFillPaint)
    }

    private fun buildTileShader(tile: AkdlOp.TileFill, tilePx: Int): CachedTileShader {
        val bitmap = Bitmap.createBitmap(tilePx, tilePx, Bitmap.Config.ARGB_8888)
        val tileCanvas = AndroidCanvas(bitmap)
        val scale = tilePx.toFloat() / tile.size.toFloat()
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = tile.argb
            strokeWidth = (tile.width * scale).toFloat().coerceAtLeast(1f)
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        val edgeY = (tile.edgeY * scale).toFloat()
        val midY = (tile.middleY * scale).toFloat()
        val halfX = tilePx * 0.5f
        val endX = tilePx.toFloat()
        val cellPath = Path()
        // Draw cell plus ±tilePx vertical neighbors so anti-aliased strokes wrap seamlessly
        for (shiftY in floatArrayOf(-endX, 0f, endX)) {
            cellPath.reset()
            cellPath.moveTo(0f, edgeY + shiftY)
            if (tile.zigzag) {
                cellPath.lineTo(halfX, midY + shiftY)
                cellPath.lineTo(endX, edgeY + shiftY)
            } else {
                cellPath.quadTo(halfX, midY + shiftY, endX, edgeY + shiftY)
            }
            tileCanvas.drawPath(cellPath, p)
        }
        val shader = BitmapShader(bitmap, Shader.TileMode.REPEAT, Shader.TileMode.REPEAT)
        return CachedTileShader(bitmap = bitmap, shader = shader, scale = scale)
    }

    private fun drawImageOp(
        canvas: AndroidCanvas,
        op: AkdlOp.Image,
        bitmap: Bitmap?,
        surfaceRaisedArgb: Int,
        separatorArgb: Int,
        textSecondaryArgb: Int,
    ) {
        if (bitmap == null || bitmap.isRecycled) {
            drawPlaceholderOp(
                canvas = canvas,
                kind = AkdlDecoder.PLACEHOLDER_PENDING_IMAGE,
                rect = op.dst,
                label = "",
                surfaceRaisedArgb = surfaceRaisedArgb,
                separatorArgb = separatorArgb,
                textSecondaryArgb = textSecondaryArgb,
            )
            return
        }
        val bw = bitmap.width
        val bh = bitmap.height
        val sx0 = (op.crop.x.coerceIn(0.0, 1.0) * bw).roundToInt().coerceIn(0, bw)
        val sy0 = (op.crop.y.coerceIn(0.0, 1.0) * bh).roundToInt().coerceIn(0, bh)
        val sx1 = ((op.crop.x + op.crop.width).coerceIn(0.0, 1.0) * bw).roundToInt().coerceIn(sx0, bw)
        val sy1 = ((op.crop.y + op.crop.height).coerceIn(0.0, 1.0) * bh).roundToInt().coerceIn(sy0, bh)
        srcRect.set(
            sx0,
            sy0,
            max(sx0 + 1, sx1).coerceAtMost(bw),
            max(sy0 + 1, sy1).coerceAtMost(bh),
        )
        dstRectF.set(
            op.dst.x.toFloat(),
            op.dst.y.toFloat(),
            (op.dst.x + op.dst.width).toFloat(),
            (op.dst.y + op.dst.height).toFloat(),
        )
        val flipH = (op.flipFlags and AkdlDecoder.FLIP_HORIZONTAL) != 0
        val flipV = (op.flipFlags and AkdlDecoder.FLIP_VERTICAL) != 0
        if (flipH || flipV) {
            canvas.save()
            canvas.scale(
                if (flipH) -1f else 1f,
                if (flipV) -1f else 1f,
                dstRectF.centerX(),
                dstRectF.centerY(),
            )
            canvas.drawBitmap(bitmap, srcRect, dstRectF, imagePaint)
            canvas.restore()
        } else {
            canvas.drawBitmap(bitmap, srcRect, dstRectF, imagePaint)
        }
    }

    private fun drawPlaceholderOp(
        canvas: AndroidCanvas,
        kind: Int,
        rect: AkdlRect,
        label: String,
        surfaceRaisedArgb: Int,
        separatorArgb: Int,
        textSecondaryArgb: Int,
    ) {
        dstRectF.set(
            rect.x.toFloat(),
            rect.y.toFloat(),
            (rect.x + rect.width).toFloat(),
            (rect.y + rect.height).toFloat(),
        )
        val corner = min(10f, min(dstRectF.width(), dstRectF.height()) * 0.15f)
        fillPaint.shader = null
        fillPaint.color = surfaceRaisedArgb
        canvas.drawRoundRect(dstRectF, corner, corner, fillPaint)

        strokePaint.color = separatorArgb
        strokePaint.strokeWidth = 1.5f
        strokePaint.strokeCap = Paint.Cap.ROUND
        strokePaint.strokeJoin = Paint.Join.ROUND
        strokePaint.pathEffect = placeholderDashEffect
        canvas.drawRoundRect(dstRectF, corner, corner, strokePaint)
        strokePaint.pathEffect = null

        val displayText = label.ifBlank {
            when (kind) {
                AkdlDecoder.PLACEHOLDER_FAILED_IMAGE -> ClarityStrings.boardImageFailed
                AkdlDecoder.PLACEHOLDER_EMBED -> ClarityStrings.boardEmbedPlaceholder
                else -> "Loading image…"
            }
        }
        textPaint.color = textSecondaryArgb
        textPaint.textSize = min(14f, (dstRectF.height() * 0.22f).coerceIn(10f, 14f))
        textPaint.typeface = Typeface.SANS_SERIF
        textPaint.textAlign = Paint.Align.CENTER
        val fm = textPaint.fontMetrics
        val baselineY = dstRectF.centerY() - (fm.ascent + fm.descent) * 0.5f
        canvas.drawText(displayText, dstRectF.centerX(), baselineY, textPaint)
    }

    private fun drawFrameLabels(
        canvas: AndroidCanvas,
        frames: List<BoardFrameInfo>,
        camera: BoardCameraState,
        density: Float,
        viewportW: Float,
        viewportH: Float,
        backgroundArgb: Int,
    ) {
        if (frames.isEmpty()) return
        val isLightBg = isLightArgb(backgroundArgb)
        val pillBg = if (isLightBg) 0xEBEEF2F5.toInt() else 0xEB25282D.toInt()
        val pillBorder = if (isLightBg) 0x26000000 else 0x2EFFFFFF
        val pillText = if (isLightBg) 0xFF333B44.toInt() else 0xFFD9DFE6.toInt()

        overlayTextPaint.textSize = 11.5f * density
        overlayTextPaint.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
        overlayTextPaint.textAlign = Paint.Align.LEFT
        val fm = overlayTextPaint.fontMetrics
        val textH = fm.descent - fm.ascent
        val padH = 8f * density
        val padV = 4f * density
        val gap = 6f * density
        val radius = 6f * density

        for (frame in frames) {
            val label = frame.name.ifBlank { "Frame" }
            val sx = camera.sceneToScreenX(frame.x)
            val sy = camera.sceneToScreenY(frame.y)
            if (sx > viewportW + 200f || sy < -60f || sy > viewportH + 60f) continue
            val textW = overlayTextPaint.measureText(label)
            val pillW = textW + padH * 2f
            val pillH = textH + padV * 2f
            val top = sy - pillH - gap
            dstRectF.set(sx, top, sx + pillW, top + pillH)
            if (dstRectF.right < 0f || dstRectF.left > viewportW) continue

            overlayFillPaint.color = pillBg
            canvas.drawRoundRect(dstRectF, radius, radius, overlayFillPaint)
            overlayStrokePaint.color = pillBorder
            overlayStrokePaint.strokeWidth = 1f * density
            canvas.drawRoundRect(dstRectF, radius, radius, overlayStrokePaint)
            overlayTextPaint.color = pillText
            canvas.drawText(label, sx + padH, top + padV - fm.ascent, overlayTextPaint)
        }
    }

    private fun drawLaserTrail(
        canvas: AndroidCanvas,
        colorHex: String,
        points: List<uniffi.alkemio_ffi.BoardPoint>,
        camera: BoardCameraState,
        density: Float,
    ) {
        if (points.size < 2) return
        val baseColor = parseBoardColor(colorHex, 0xFFE53935.toInt())
        overlayPath.reset()
        overlayPath.moveTo(
            camera.sceneToScreenX(points[0].x),
            camera.sceneToScreenY(points[0].y),
        )
        for (i in 1 until points.size) {
            overlayPath.lineTo(
                camera.sceneToScreenX(points[i].x),
                camera.sceneToScreenY(points[i].y),
            )
        }
        overlayStrokePaint.strokeCap = Paint.Cap.ROUND
        overlayStrokePaint.strokeJoin = Paint.Join.ROUND
        // Soft outer glow
        overlayStrokePaint.color = (baseColor and 0x00FFFFFF) or 0x55000000
        overlayStrokePaint.strokeWidth = 8f * density
        canvas.drawPath(overlayPath, overlayStrokePaint)
        // Bright inner laser beam
        overlayStrokePaint.color = baseColor or 0xFF000000.toInt()
        overlayStrokePaint.strokeWidth = 3f * density
        canvas.drawPath(overlayPath, overlayStrokePaint)
    }

    private fun drawCollaboratorCursor(
        canvas: AndroidCanvas,
        name: String,
        colorHex: String,
        sceneX: Double,
        sceneY: Double,
        isFollowed: Boolean,
        camera: BoardCameraState,
        density: Float,
        accentArgb: Int,
    ) {
        val sx = camera.sceneToScreenX(sceneX)
        val sy = camera.sceneToScreenY(sceneY)
        val cursorColor = parseBoardColor(colorHex, accentArgb)

        // Subtle halo when followed
        if (isFollowed) {
            overlayStrokePaint.color = cursorColor
            overlayStrokePaint.strokeWidth = 2f * density
            canvas.drawCircle(sx, sy, 14f * density, overlayStrokePaint)
        }

        // Crisp pointer arrow (constant screen size)
        overlayPath.reset()
        overlayPath.moveTo(sx, sy)
        overlayPath.lineTo(sx, sy + 16f * density)
        overlayPath.lineTo(sx + 4.5f * density, sy + 12f * density)
        overlayPath.lineTo(sx + 11.5f * density, sy + 12.5f * density)
        overlayPath.close()

        overlayFillPaint.color = cursorColor
        canvas.drawPath(overlayPath, overlayFillPaint)
        overlayStrokePaint.color = AndroidColor.WHITE
        overlayStrokePaint.strokeWidth = 1.5f * density
        overlayStrokePaint.strokeJoin = Paint.Join.ROUND
        canvas.drawPath(overlayPath, overlayStrokePaint)

        // Collaborator name pill
        if (name.isNotBlank()) {
            overlayTextPaint.textSize = 11f * density
            overlayTextPaint.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            overlayTextPaint.textAlign = Paint.Align.LEFT
            val fm = overlayTextPaint.fontMetrics
            val textW = overlayTextPaint.measureText(name)
            val textH = fm.descent - fm.ascent
            val padH = 7f * density
            val padV = 3f * density
            val left = sx + 10f * density
            val top = sy + 13f * density
            dstRectF.set(left, top, left + textW + padH * 2f, top + textH + padV * 2f)
            overlayFillPaint.color = cursorColor
            canvas.drawRoundRect(dstRectF, 6f * density, 6f * density, overlayFillPaint)

            overlayTextPaint.color = bestContrastTextArgb(cursorColor)
            canvas.drawText(name, left + padH, top + padV - fm.ascent, overlayTextPaint)
        }
    }

    private fun drawFloatingReactions(
        canvas: AndroidCanvas,
        reactions: List<BoardFloatingReaction>,
        camera: BoardCameraState,
        density: Float,
        surfaceRaisedArgb: Int,
        separatorArgb: Int,
        textPrimaryArgb: Int,
    ) {
        val nowMs = System.currentTimeMillis()
        overlayTextPaint.textSize = 18f * density
        overlayTextPaint.textAlign = Paint.Align.CENTER
        val fm = overlayTextPaint.fontMetrics

        for (reaction in reactions) {
            val ageMs = (nowMs - reaction.createdAtMs).coerceAtLeast(0L)
            val progress = (ageMs.toFloat() / reaction.durationMs.coerceAtLeast(1L).toFloat()).coerceIn(0f, 1f)
            val alpha = ((1f - progress * 0.7f) * 255f).roundToInt().coerceIn(0, 255)
            val sx = camera.sceneToScreenX(reaction.x)
            val sy = camera.sceneToScreenY(reaction.y) - (progress * 36f * density)

            val radius = 18f * density
            overlayFillPaint.color = surfaceRaisedArgb
            overlayFillPaint.alpha = alpha
            canvas.drawCircle(sx, sy, radius, overlayFillPaint)
            overlayStrokePaint.color = separatorArgb
            overlayStrokePaint.strokeWidth = 1f * density
            overlayStrokePaint.alpha = alpha
            canvas.drawCircle(sx, sy, radius, overlayStrokePaint)

            overlayTextPaint.color = textPrimaryArgb
            overlayTextPaint.alpha = alpha
            canvas.drawText(reaction.emoji, sx, sy - (fm.ascent + fm.descent) * 0.5f, overlayTextPaint)
        }
        overlayFillPaint.alpha = 255
        overlayStrokePaint.alpha = 255
        overlayTextPaint.alpha = 255
    }

    private fun getOrDecodeOps(item: BoardDrawItem): List<AkdlOp> {
        val key = DecodedItemKey(item.id, item.epoch)
        decodedCache.get(key)?.let { return it }
        val decoded = runCatching { AkdlDecoder.decode(item.ops) }.getOrDefault(emptyList())
        decodedCache.put(key, decoded)
        return decoded
    }

    private fun intersectsRect(bounds: BoardRect, visible: BoardRect, margin: Double): Boolean {
        val bLeft = bounds.x - margin
        val bTop = bounds.y - margin
        val bRight = bounds.x + bounds.width + margin
        val bBottom = bounds.y + bounds.height + margin
        return bLeft <= visible.x + visible.width &&
            bRight >= visible.x &&
            bTop <= visible.y + visible.height &&
            bBottom >= visible.y
    }

    private fun mapExcalidrawFont(fontId: Int): Typeface = when (fontId) {
        3, 8 -> Typeface.MONOSPACE
        1, 4 -> Typeface.SERIF
        else -> Typeface.SANS_SERIF
    }
}

internal fun parseBoardColor(raw: String?, fallbackArgb: Int): Int {
    val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return fallbackArgb
    if (trimmed.equals("transparent", ignoreCase = true)) return fallbackArgb
    val hex = if (trimmed.startsWith("#")) trimmed.substring(1) else return fallbackArgb
    return when (hex.length) {
        3 -> {
            val r = hex[0].digitToIntOrNull(16) ?: return fallbackArgb
            val g = hex[1].digitToIntOrNull(16) ?: return fallbackArgb
            val b = hex[2].digitToIntOrNull(16) ?: return fallbackArgb
            AkdlDecoder.rgbaToArgb(r * 17, g * 17, b * 17, 255)
        }
        6 -> {
            val rgb = hex.toIntOrNull(16) ?: return fallbackArgb
            (0xFF shl 24) or rgb
        }
        8 -> {
            val rgba = hex.toLongOrNull(16) ?: return fallbackArgb
            val r = ((rgba ushr 24) and 0xFF).toInt()
            val g = ((rgba ushr 16) and 0xFF).toInt()
            val b = ((rgba ushr 8) and 0xFF).toInt()
            val a = (rgba and 0xFF).toInt()
            AkdlDecoder.rgbaToArgb(r, g, b, a)
        }
        else -> fallbackArgb
    }
}

internal fun relativeLuminance(argb: Int): Double {
    fun linearize(channel: Int): Double {
        val c = channel / 255.0
        return if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
    }
    val r = linearize((argb ushr 16) and 0xFF)
    val g = linearize((argb ushr 8) and 0xFF)
    val b = linearize(argb and 0xFF)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

/**
 * Picks dark ink (`#141619`) or pure white (`#FFFFFF`) based on higher WCAG 2.1 contrast
 * ratio against [bgArgb], guaranteeing optimal readability across teal, amber, and pastel pills.
 */
internal fun bestContrastTextArgb(bgArgb: Int): Int {
    val bgLum = relativeLuminance(bgArgb)
    val darkInk = 0xFF141619.toInt()
    val darkLum = relativeLuminance(darkInk)
    val contrastWhite = (1.0 + 0.05) / (bgLum + 0.05)
    val contrastDark = (max(bgLum, darkLum) + 0.05) / (min(bgLum, darkLum) + 0.05)
    return if (contrastDark >= contrastWhite) darkInk else AndroidColor.WHITE
}

internal fun isLightArgb(argb: Int): Boolean = relativeLuminance(argb) > 0.35

/**
 * Picks high-contrast selection/marquee/binding overlay accent from the BOARD background luminance
 * (`#0B7285` on light boards -> 5.56:1 on white, `#2EC4DA` on dark boards -> > 7.5:1), never from
 * the app's Dark Mode UI theme.
 */
internal fun boardOverlayAccentArgb(boardBgArgb: Int): Int =
    if (isLightArgb(boardBgArgb)) 0xFF0B7285.toInt() else 0xFF2EC4DA.toInt()

/**
 * Bounded byte-budget LRU coordinator for board images with a per-viewport eviction guard
 * (`evictedInPass`) that mathematically prevents perpetual re-decode/placeholder flicker
 * when visible images exceed cache capacity.
 */
internal class BoardImageDecodeCoordinator<T : Any>(
    val maxSizeKb: Int,
    private val sizeOfKb: (T) -> Int,
) {
    private val lock = Any()
    private val cache = LinkedHashMap<String, T>(16, 0.75f, true)
    private var currentSizeKb: Int = 0
    private val pendingDecodeIds = LinkedHashSet<String>()
    private val evictedInPass = HashSet<String>()
    private val failedDecodePaths = HashMap<String, String>()

    /** Caps any single decoded bitmap to `<= cacheMaxBytes / 4` so it can never self-evict. */
    val maxSingleItemBytes: Long = (maxSizeKb.toLong() * 1024L / 4L).coerceAtLeast(64L * 1024L)

    fun get(fileId: String): T? = synchronized(lock) { cache[fileId] }

    fun requestDecodeIfNeeded(fileId: String, path: String): Boolean = synchronized(lock) {
        if (cache.containsKey(fileId)) return false
        if (evictedInPass.contains(fileId)) return false
        if (failedDecodePaths[fileId] == path) return false
        pendingDecodeIds.add(fileId)
    }

    fun drainPendingBatch(): List<String> = synchronized(lock) {
        if (pendingDecodeIds.isEmpty()) return emptyList()
        val batch = pendingDecodeIds.toList()
        pendingDecodeIds.clear()
        batch
    }

    fun shouldDecodeNow(fileId: String, path: String): Boolean = synchronized(lock) {
        !cache.containsKey(fileId) &&
            !evictedInPass.contains(fileId) &&
            failedDecodePaths[fileId] != path
    }

    fun put(fileId: String, value: T): Boolean = synchronized(lock) {
        val itemKb = sizeOfKb(value).coerceAtLeast(1)
        if (itemKb > maxSizeKb) {
            // Single entry exceeds entire cache budget: do not thrash; mark evicted for this pass
            evictedInPass.add(fileId)
            return false
        }
        cache.remove(fileId)?.let { prev ->
            currentSizeKb -= sizeOfKb(prev).coerceAtLeast(1)
        }
        cache[fileId] = value
        currentSizeKb += itemKb
        val it = cache.entries.iterator()
        while (currentSizeKb > maxSizeKb && it.hasNext()) {
            val eldest = it.next()
            if (eldest.key == fileId) break
            currentSizeKb -= sizeOfKb(eldest.value).coerceAtLeast(1)
            evictedInPass.add(eldest.key)
            it.remove()
        }
        true
    }

    fun markDecodeFailed(fileId: String, path: String) = synchronized(lock) {
        failedDecodePaths[fileId] = path
    }

    /** Clears the per-pass eviction guard when camera settles or assets change; returns true if any keys were evicted. */
    fun resetEvictionGuard(): Boolean = synchronized(lock) {
        if (evictedInPass.isEmpty()) return false
        evictedInPass.clear()
        true
    }
}

internal fun computeBoardImageSampleSize(
    outWidth: Int,
    outHeight: Int,
    maxDimension: Int = 2048,
    maxByteBudget: Long = 8L * 1024L * 1024L,
): Int {
    if (outWidth <= 0 || outHeight <= 0) return 1
    var sample = 1
    while (true) {
        val scaledW = (outWidth / sample).coerceAtLeast(1)
        val scaledH = (outHeight / sample).coerceAtLeast(1)
        val approxBytes = scaledW.toLong() * scaledH.toLong() * 4L
        if (scaledW <= maxDimension && scaledH <= maxDimension && approxBytes <= maxByteBudget) {
            return sample
        }
        if (scaledW <= 1 && scaledH <= 1) return sample
        sample *= 2
    }
}

private fun decodeBoardBitmapBounded(
    path: String,
    maxDimension: Int = 2048,
    maxByteBudget: Long = 8L * 1024L * 1024L,
): Bitmap? = runCatching {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching null
    val sample = computeBoardImageSampleSize(bounds.outWidth, bounds.outHeight, maxDimension, maxByteBudget)
    BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
}.getOrNull()

internal fun resolveTextLinePaintAlign(align: Int): Paint.Align = when (align) {
    AkdlDecoder.ALIGN_CENTER -> Paint.Align.CENTER
    AkdlDecoder.ALIGN_RIGHT -> Paint.Align.RIGHT
    else -> Paint.Align.LEFT
}

/**
 * Rust `Op::TextLine.x` is already the text anchor (`0` left, `w/2` center, `w` right)
 * and Android `Paint.Align` anchors directly on `drawX` — never offset by `width`.
 */
internal fun resolveTextLineDrawX(op: AkdlOp.TextLine): Float = op.x.toFloat()
