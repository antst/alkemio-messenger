package io.alkem.messenger.ui.collab

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import uniffi.alkemio_ffi.BoardArrowType
import uniffi.alkemio_ffi.BoardArrowhead
import uniffi.alkemio_ffi.BoardCommand
import uniffi.alkemio_ffi.BoardFillStyle
import uniffi.alkemio_ffi.BoardImageCrop
import uniffi.alkemio_ffi.BoardStrokeStyle
import uniffi.alkemio_ffi.BoardStyleField
import uniffi.alkemio_ffi.BoardStylePatch
import uniffi.alkemio_ffi.BoardTextAlign
import uniffi.alkemio_ffi.BoardTimer
import uniffi.alkemio_ffi.BoardTool
import uniffi.alkemio_ffi.BoardUiState
import uniffi.alkemio_ffi.CollabBanner
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.CollabStatus
import kotlin.math.roundToInt

internal data class BoardStatusPillSpec(
    val icon: ClarityIcon,
    val label: String,
    val isTintedSelection: Boolean = false,
    val isWarning: Boolean = false,
    val isDanger: Boolean = false,
)

/**
 * Resolves the calm Clarity status pill matching `MemoEditorScreen` & `client-web` 1:1:
 * - `CONNECTING` / `LOADING` checked before `!isEditable` so tablets never flash `"View only"` while connecting.
 * - `Live + (SAVED | SAVING | UNCONFIRMED)` -> calm `"Saved"`; `"Saving…"` only when `DRAINING` with unsaved edits.
 */
internal fun resolveBoardStatusPill(
    status: CollabStatus,
    isEditable: Boolean,
    closingBlocked: Boolean,
): BoardStatusPillSpec {
    val isDrainingUnsaved = status.phase == CollabPhase.DRAINING &&
        status.hasUnsavedEdits &&
        (status.save == CollabSaveState.SAVING || status.save == CollabSaveState.UNCONFIRMED)
    return when {
        closingBlocked || status.banner == CollabBanner.DOCUMENT_DELETED || status.banner == CollabBanner.UNAVAILABLE ->
            BoardStatusPillSpec(ClarityIcon.StatusAlert, ClarityStrings.docStatusProblem, isDanger = true)
        status.phase == CollabPhase.CONNECTING ->
            BoardStatusPillSpec(ClarityIcon.StatusRefresh, ClarityStrings.docStatusConnecting)
        status.phase == CollabPhase.LOADING ->
            BoardStatusPillSpec(ClarityIcon.StatusRefresh, ClarityStrings.docStatusLoading)
        !isEditable || status.viewOnly || status.banner == CollabBanner.SINGLE_EDITOR || status.banner == CollabBanner.NO_EDIT_PERMISSION ->
            BoardStatusPillSpec(ClarityIcon.DocViewOnly, ClarityStrings.boardViewOnly, isTintedSelection = true)
        status.phase == CollabPhase.RECONNECTING ->
            BoardStatusPillSpec(ClarityIcon.StatusRefresh, ClarityStrings.docStatusReconnecting)
        status.phase == CollabPhase.OFFLINE ->
            BoardStatusPillSpec(ClarityIcon.DocOffline, ClarityStrings.docStatusOffline, isWarning = true)
        status.save == CollabSaveState.DELAYED ->
            BoardStatusPillSpec(ClarityIcon.DocSaveDelayed, ClarityStrings.docStatusSaveDelayed, isWarning = true)
        isDrainingUnsaved ->
            BoardStatusPillSpec(ClarityIcon.DocSaving, ClarityStrings.docStatusSaving)
        else ->
            BoardStatusPillSpec(ClarityIcon.DocSaved, ClarityStrings.docStatusSaved)
    }
}

/**
 * Maps all 11 [CollabBanner] variants to Clarity strings matching `MemoEditorScreen` 1:1.
 */
internal fun resolveBoardBannerText(banner: CollabBanner): String = when (banner) {
    CollabBanner.DOCUMENT_DELETED -> ClarityStrings.docBannerDeleted
    CollabBanner.UNAVAILABLE -> ClarityStrings.docBannerUnavailable
    CollabBanner.EDITS_NOT_SAVED -> ClarityStrings.docBannerNotSaved
    CollabBanner.SIZE_LIMIT -> ClarityStrings.docBannerSizeLimit
    CollabBanner.CONTENT_REFUSED -> ClarityStrings.docBannerChangeRefused
    CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS -> ClarityStrings.docBannerAccessChanged
    CollabBanner.SINGLE_EDITOR -> ClarityStrings.docBannerSingleEditor
    CollabBanner.NO_EDIT_PERMISSION -> ClarityStrings.docBannerNoEditAccess
    CollabBanner.ROOM_FULL -> ClarityStrings.docBannerFull
    CollabBanner.OFFLINE -> ClarityStrings.docBannerOffline
    CollabBanner.JOURNAL_RESTORED -> ClarityStrings.docBannerRestored
}

internal fun isBoardBannerDanger(banner: CollabBanner): Boolean = when (banner) {
    CollabBanner.DOCUMENT_DELETED,
    CollabBanner.UNAVAILABLE,
    CollabBanner.EDITS_NOT_SAVED,
    CollabBanner.SIZE_LIMIT,
    CollabBanner.CONTENT_REFUSED,
    CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS,
    -> true
    else -> false
}

@Composable
internal fun BoardStatusBanner(
    banner: CollabBanner?,
    statusMessage: String?,
    phase: CollabPhase,
    hasSafeBrowserUrl: Boolean,
    onExportMyVersion: () -> Unit,
    onRetry: () -> Unit,
    onReloadSaved: () -> Unit,
    onDiscardLocalEdits: () -> Unit,
    onOpenBrowser: () -> Unit,
    onClose: () -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val text = when {
        banner != null -> resolveBoardBannerText(banner)
        !statusMessage.isNullOrBlank() -> statusMessage
        phase == CollabPhase.RECONNECTING -> ClarityStrings.docStatusReconnecting
        else -> return
    }
    val isDanger = banner != null && isBoardBannerDanger(banner)

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceRaised)
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
    ) {
        ClarityIconView(
            icon = ClarityIcon.StatusAlert,
            size = 16.dp,
            tint = if (isDanger) colors.danger else colors.warning,
        )
        Text(
            text = text,
            style = type.caption,
            color = colors.textPrimary,
            modifier = Modifier.weight(1f),
        )
        when (banner) {
            CollabBanner.DOCUMENT_DELETED -> {
                TextButton(onClick = onExportMyVersion) {
                    Text(ClarityStrings.docActionExportMine, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
                TextButton(onClick = onClose) {
                    Text(ClarityStrings.inspectorClose, style = type.caption, color = colors.textSecondary)
                }
            }
            CollabBanner.UNAVAILABLE -> {
                if (hasSafeBrowserUrl) {
                    TextButton(onClick = onOpenBrowser) {
                        Text(ClarityStrings.docOpenInBrowser, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                    }
                }
                TextButton(onClick = onRetry) {
                    Text(ClarityStrings.actionRetry, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
            }
            CollabBanner.EDITS_NOT_SAVED,
            CollabBanner.SIZE_LIMIT,
            CollabBanner.CONTENT_REFUSED,
            CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS,
            -> {
                // WP-COLLAB-5a: ended unsaveable sessions require Export / Reload Saved / Discard
                // rather than retry().
                TextButton(onClick = onExportMyVersion) {
                    Text(ClarityStrings.docActionExportMine, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
                TextButton(onClick = onReloadSaved) {
                    Text(ClarityStrings.docActionReloadSaved, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
                TextButton(onClick = onDiscardLocalEdits) {
                    Text(ClarityStrings.docActionDiscard, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.danger)
                }
            }
            CollabBanner.SINGLE_EDITOR -> {
                TextButton(onClick = onRetry) {
                    Text(ClarityStrings.docActionTryAgain, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
            }
            CollabBanner.ROOM_FULL,
            CollabBanner.OFFLINE,
            -> {
                TextButton(onClick = onRetry) {
                    Text(ClarityStrings.docActionRetryNow, style = type.caption.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
            }
            else -> {
                TextButton(onClick = onDismiss) {
                    Text(ClarityStrings.inspectorClose, style = type.caption, color = colors.textSecondary)
                }
            }
        }
    }
    HorizontalDivider(color = colors.separator)
}

@Composable
internal fun BoardStatusPill(
    status: CollabStatus,
    isEditable: Boolean,
    closingBlocked: Boolean,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val spec = resolveBoardStatusPill(status, isEditable, closingBlocked)
    val bg = when {
        spec.isTintedSelection -> colors.surfaceSelected
        else -> colors.surfaceRaised
    }
    val border = when {
        spec.isDanger -> colors.danger.copy(alpha = 0.55f)
        spec.isWarning -> colors.warning.copy(alpha = 0.55f)
        spec.isTintedSelection -> colors.accent.copy(alpha = 0.55f)
        else -> colors.separator
    }
    val iconTint = when {
        spec.isDanger -> colors.danger
        spec.isWarning -> colors.warning
        spec.isTintedSelection -> colors.textPrimary
        else -> colors.textSecondary
    }
    val textColor = when {
        spec.isDanger -> colors.danger
        else -> colors.textPrimary
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier
            .height(28.dp)
            .clip(CircleShape)
            .background(bg)
            .border(1.dp, border, CircleShape)
            .padding(horizontal = 9.dp),
    ) {
        ClarityIconView(icon = spec.icon, size = 13.dp, tint = iconTint)
        Text(
            text = spec.label,
            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
            color = textColor,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * Single floating Clarity Tool Palette centered 8 dp below the 56 dp header on editable tablets (`sw >= 600dp`).
 */
@Composable
internal fun FloatingBoardToolPalette(
    ui: BoardUiState,
    onSelectTool: (BoardTool) -> Unit,
    onPickImage: () -> Unit,
    onToggleToolLocked: () -> Unit,
    onUndo: () -> Unit,
    onRedo: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val tools = listOf(
        Triple(BoardTool.SELECT, ClarityIcon.BoardSelect, ClarityStrings.boardToolSelect),
        Triple(BoardTool.HAND, ClarityIcon.BoardHand, ClarityStrings.boardToolHand),
        Triple(BoardTool.RECTANGLE, ClarityIcon.BoardRectangle, ClarityStrings.boardToolRectangle),
        Triple(BoardTool.DIAMOND, ClarityIcon.BoardDiamond, ClarityStrings.boardToolDiamond),
        Triple(BoardTool.ELLIPSE, ClarityIcon.BoardEllipse, ClarityStrings.boardToolEllipse),
        Triple(BoardTool.ARROW, ClarityIcon.BoardArrow, ClarityStrings.boardToolArrow),
        Triple(BoardTool.LINE, ClarityIcon.BoardLine, ClarityStrings.boardToolLine),
        Triple(BoardTool.DRAW, ClarityIcon.BoardDraw, ClarityStrings.boardToolDraw),
        Triple(BoardTool.TEXT, ClarityIcon.BoardText, ClarityStrings.boardToolText),
    )
    val extraTools = listOf(
        Triple(BoardTool.FRAME, ClarityIcon.BoardFrame, ClarityStrings.boardToolFrame),
        Triple(BoardTool.ERASER, ClarityIcon.BoardEraser, ClarityStrings.boardToolEraser),
        Triple(BoardTool.LASER, ClarityIcon.BoardLaser, ClarityStrings.boardToolLaser),
    )

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        modifier = modifier
            .shadow(4.dp, shape)
            .clip(shape)
            .background(colors.surfaceOverlay)
            .border(1.dp, colors.separator, shape)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 6.dp, vertical = 4.dp),
    ) {
        tools.forEach { (tool, icon, label) ->
            ToolPaletteButton(
                icon = icon,
                label = label,
                isSelected = ui.tool == tool,
                onClick = { onSelectTool(tool) },
            )
        }
        ToolPaletteButton(
            icon = ClarityIcon.BoardImage,
            label = ClarityStrings.boardToolImage,
            isSelected = false,
            onClick = onPickImage,
        )
        extraTools.forEach { (tool, icon, label) ->
            ToolPaletteButton(
                icon = icon,
                label = label,
                isSelected = ui.tool == tool,
                onClick = { onSelectTool(tool) },
            )
        }

        PaletteSeparator()

        ToolPaletteButton(
            icon = ClarityIcon.BoardLock,
            label = ClarityStrings.boardToolLock,
            isSelected = ui.toolLocked,
            onClick = onToggleToolLocked,
        )

        PaletteSeparator()

        ToolPaletteButton(
            icon = ClarityIcon.MemoUndo,
            label = ClarityStrings.docUndo,
            isSelected = false,
            enabled = ui.canUndo,
            onClick = onUndo,
        )
        ToolPaletteButton(
            icon = ClarityIcon.MemoRedo,
            label = ClarityStrings.docRedo,
            isSelected = false,
            enabled = ui.canRedo,
            onClick = onRedo,
        )
    }
}

@Composable
private fun PaletteSeparator() {
    Box(
        modifier = Modifier
            .padding(horizontal = 4.dp)
            .width(1.dp)
            .height(22.dp)
            .background(ClarityTheme.colors.separator),
    )
}

@Composable
private fun ToolPaletteButton(
    icon: ClarityIcon,
    label: String,
    isSelected: Boolean,
    enabled: Boolean = true,
    buttonSizeDp: Int = 34,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val btnShape = RoundedCornerShape(ClarityRadius.r6.dp)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(buttonSizeDp.dp)
            .clip(btnShape)
            .background(if (isSelected) colors.surfaceSelected else Color.Transparent)
            .then(
                if (isSelected) {
                    Modifier.border(1.dp, colors.accent.copy(alpha = 0.55f), btnShape)
                } else {
                    Modifier
                },
            )
            .alpha(if (enabled) 1f else 0.38f)
            .clickable(enabled = enabled, onClick = onClick)
            .semantics {
                contentDescription = label
                selected = isSelected
            },
    ) {
        ClarityIconView(
            icon = icon,
            size = if (buttonSizeDp <= 30) 15.dp else 17.dp,
            tint = if (isSelected) colors.textPrimary else colors.textSecondary,
        )
    }
}

internal fun shouldShowBoardStyleInspector(ui: BoardUiState): Boolean {
    if (ui.selectionCount > 0uL) return true
    return when (ui.tool) {
        BoardTool.RECTANGLE,
        BoardTool.DIAMOND,
        BoardTool.ELLIPSE,
        BoardTool.ARROW,
        BoardTool.LINE,
        BoardTool.DRAW,
        BoardTool.TEXT,
        -> true
        else -> false
    }
}

private val STROKE_SWATCHES = listOf("#1A1D21", "#0B7285", "#D92D20", "#1F9D55", "#C77700", "#7A4DD8")
private val FILL_SWATCHES = listOf("transparent", "#E3F5F8", "#FFE3E3", "#E6FCF5", "#FFF3BF", "#F3E8FF")

internal fun emptyStylePatch(): BoardStylePatch = BoardStylePatch(
    strokeColor = null,
    backgroundColor = null,
    strokeWidth = null,
    strokeStyle = null,
    fillStyle = null,
    roughness = null,
    rounded = null,
    opacity = null,
    fontFamily = null,
    fontSize = null,
    textAlign = null,
    startArrowhead = null,
    endArrowhead = null,
    arrowType = null,
)

/**
 * Contextual floating Style Inspector on editable tablets (left card; visible ONLY when
 * elements are selected or a drawing/creation tool is active). Shows `"Mixed"` badges
 * whenever selected elements disagree on a style field.
 */
internal fun computeDefaultImageCrop(
    currentCrop: BoardImageCrop?,
    itemWidth: Double,
    itemHeight: Double,
): BoardImageCrop {
    val nw = (currentCrop?.naturalWidth ?: itemWidth).coerceAtLeast(1.0)
    val nh = (currentCrop?.naturalHeight ?: itemHeight).coerceAtLeast(1.0)
    return BoardImageCrop(
        x = nw * 0.1,
        y = nh * 0.1,
        width = nw * 0.8,
        height = nh * 0.8,
        naturalWidth = nw,
        naturalHeight = nh,
    )
}

internal fun pickMiddleElbowSegment(interiorSegments: List<ULong>): ULong? {
    val valid = interiorSegments.filter { it >= 2uL }
    if (valid.isEmpty()) return null
    return valid[valid.size / 2]
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun FloatingBoardStyleInspector(
    ui: BoardUiState,
    fingerDrawEnabled: Boolean,
    selectedImageSize: Pair<Double, Double>? = null,
    onCommand: (BoardCommand) -> Unit,
    onToggleFingerDraw: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val style = ui.style
    val values = style.values
    val mixed = style.mixed.toSet()

    fun patch(transform: BoardStylePatch.() -> BoardStylePatch) {
        onCommand(BoardCommand.SetStyle(emptyStylePatch().transform()))
    }

    Column(
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .width(226.dp)
            .shadow(4.dp, shape)
            .clip(shape)
            .background(colors.surfaceOverlay)
            .border(1.dp, colors.separator, shape)
            .verticalScroll(rememberScrollState())
            .padding(ClaritySpace.s12.dp),
    ) {
        // Stroke color
        InspectorSectionHeader(
            title = ClarityStrings.boardStyleStroke,
            isMixed = BoardStyleField.STROKE_COLOR in mixed,
        )
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            STROKE_SWATCHES.forEach { hex ->
                val active = values.strokeColor?.equals(hex, ignoreCase = true) == true
                ColorSwatchButton(
                    hex = hex,
                    isSelected = active,
                    onClick = { patch { copy(strokeColor = hex) } },
                )
            }
        }

        // Fill color
        InspectorSectionHeader(
            title = ClarityStrings.boardStyleFill,
            isMixed = BoardStyleField.BACKGROUND_COLOR in mixed,
        )
        Row(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            FILL_SWATCHES.forEach { hex ->
                val active = values.backgroundColor?.equals(hex, ignoreCase = true) == true
                ColorSwatchButton(
                    hex = hex,
                    isSelected = active,
                    onClick = { patch { copy(backgroundColor = hex) } },
                )
            }
        }

        // Fill style
        InspectorSectionHeader(
            title = "Fill Style",
            isMixed = BoardStyleField.FILL_STYLE in mixed,
        )
        FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            listOf(
                BoardFillStyle.SOLID to "Solid",
                BoardFillStyle.HACHURE to "Hachure",
                BoardFillStyle.CROSS_HATCH to "Cross",
                BoardFillStyle.ZIGZAG to "Zigzag",
            ).forEach { (fs, label) ->
                InspectorChip(
                    label = label,
                    isSelected = values.fillStyle == fs,
                    onClick = { patch { copy(fillStyle = fs) } },
                )
            }
        }

        // Stroke width
        InspectorSectionHeader(
            title = ClarityStrings.boardStyleWidth,
            isMixed = BoardStyleField.STROKE_WIDTH in mixed,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            listOf(1.0 to "Thin", 2.0 to "Med", 4.0 to "Bold").forEach { (w, label) ->
                InspectorChip(
                    label = label,
                    isSelected = values.strokeWidth?.let { kotlin.math.abs(it - w) < 0.4 } == true,
                    onClick = { patch { copy(strokeWidth = w) } },
                )
            }
        }
        // Stroke style (dash)
        InspectorSectionHeader(
            title = ClarityStrings.boardStyleDash,
            isMixed = BoardStyleField.STROKE_STYLE in mixed,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            listOf(
                BoardStrokeStyle.SOLID to "Solid",
                BoardStrokeStyle.DASHED to "Dash",
                BoardStrokeStyle.DOTTED to "Dot",
            ).forEach { (ss, label) ->
                InspectorChip(
                    label = label,
                    isSelected = values.strokeStyle == ss,
                    onClick = { patch { copy(strokeStyle = ss) } },
                )
            }
        }

        // Corners & Sloppiness
        InspectorSectionHeader(
            title = "${ClarityStrings.boardStyleCorners} · ${ClarityStrings.boardStyleSloppiness}",
            isMixed = BoardStyleField.ROUNDED in mixed || BoardStyleField.ROUGHNESS in mixed,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            InspectorChip(
                label = "Sharp",
                isSelected = values.rounded == false,
                onClick = { patch { copy(rounded = false) } },
            )
            InspectorChip(
                label = "Round",
                isSelected = values.rounded == true,
                onClick = { patch { copy(rounded = true) } },
            )
            InspectorChip(
                label = "Clean",
                isSelected = values.roughness?.let { it < 0.5 } == true,
                onClick = { patch { copy(roughness = 0.0) } },
            )
            InspectorChip(
                label = "Sketch",
                isSelected = values.roughness?.let { it >= 0.5 } == true,
                onClick = { patch { copy(roughness = 1.0) } },
            )
        }

        // Opacity
        InspectorSectionHeader(
            title = ClarityStrings.boardStyleOpacity,
            isMixed = BoardStyleField.OPACITY in mixed,
        )
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            listOf(25.0, 50.0, 75.0, 100.0).forEach { pct ->
                InspectorChip(
                    label = "${pct.roundToInt()}%",
                    isSelected = values.opacity?.let { kotlin.math.abs(it - pct) < 5.0 } == true,
                    onClick = { patch { copy(opacity = pct) } },
                )
            }
        }

        // Arrow controls (when Arrow tool or arrow properties present)
        if (ui.tool == BoardTool.ARROW || values.arrowType != null || values.endArrowhead != null) {
            InspectorSectionHeader(
                title = ClarityStrings.boardStyleArrowType,
                isMixed = BoardStyleField.ARROW_TYPE in mixed || BoardStyleField.END_ARROWHEAD in mixed,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf(
                    BoardArrowType.STRAIGHT to "Straight",
                    BoardArrowType.CURVED to "Curved",
                    BoardArrowType.ELBOW to "Elbow",
                ).forEach { (at, label) ->
                    InspectorChip(
                        label = label,
                        isSelected = values.arrowType == at,
                        onClick = { patch { copy(arrowType = at) } },
                    )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf(
                    BoardArrowhead.NONE to "None",
                    BoardArrowhead.ARROW to "Arrow",
                    BoardArrowhead.TRIANGLE to "Tri",
                    BoardArrowhead.DOT to "Dot",
                ).forEach { (ah, label) ->
                    InspectorChip(
                        label = label,
                        isSelected = values.endArrowhead == ah,
                        onClick = { patch { copy(endArrowhead = ah) } },
                    )
                }
            }
        }

        // Authoritative Elbow Segments pinning (driven strictly by Rust BoardUiState)
        val elbowId = ui.selectedElbowId
        val midElbowSeg = if (elbowId != null) pickMiddleElbowSegment(ui.selectedElbowInteriorSegments) else null
        if (elbowId != null && midElbowSeg != null) {
            val isMidPinned = midElbowSeg in ui.selectedElbowPinnedSegments
            InspectorSectionHeader(title = "Elbow Segments", isMixed = false)
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                InspectorChip(
                    label = "Pin Mid",
                    isSelected = isMidPinned,
                    onClick = {
                        onCommand(
                            BoardCommand.PinElbowSegment(
                                elementId = elbowId,
                                segmentIndex = midElbowSeg,
                                pinned = !isMidPinned,
                            ),
                        )
                    },
                )
                InspectorChip(
                    label = "Reset Pins",
                    isSelected = false,
                    onClick = {
                        for (segIdx in ui.selectedElbowPinnedSegments) {
                            onCommand(
                                BoardCommand.PinElbowSegment(
                                    elementId = elbowId,
                                    segmentIndex = segIdx,
                                    pinned = false,
                                ),
                            )
                        }
                    },
                )
            }
        }

        // Authoritative Image Crop controls (driven strictly by Rust BoardUiState)
        val selectedImgId = ui.selectedImageId
        if (selectedImgId != null) {
            val (itemW, itemH) = selectedImageSize ?: (400.0 to 300.0)
            InspectorSectionHeader(title = "Image Crop", isMixed = false)
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                InspectorChip(
                    label = "Crop",
                    isSelected = ui.selectedImageCrop != null,
                    onClick = {
                        onCommand(
                            BoardCommand.SetImageCrop(
                                elementId = selectedImgId,
                                crop = computeDefaultImageCrop(ui.selectedImageCrop, itemW, itemH),
                            ),
                        )
                    },
                )
                InspectorChip(
                    label = "Reset Crop",
                    isSelected = false,
                    onClick = {
                        onCommand(BoardCommand.SetImageCrop(elementId = selectedImgId, crop = null))
                    },
                )
            }
        }

        // Text controls (separate Size & Align rows so there are never two adjacent `L` chips)
        if (ui.tool == BoardTool.TEXT || values.fontSize != null || values.textAlign != null) {
            InspectorSectionHeader(
                title = ClarityStrings.boardStyleTextSize,
                isMixed = BoardStyleField.FONT_SIZE in mixed || BoardStyleField.TEXT_ALIGN in mixed,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf(14.0 to "S", 18.0 to "M", 24.0 to "L", 32.0 to "XL").forEach { (sz, label) ->
                    InspectorChip(
                        label = label,
                        isSelected = values.fontSize?.let { kotlin.math.abs(it - sz) < 2.5 } == true,
                        onClick = { patch { copy(fontSize = sz) } },
                    )
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf(
                    BoardTextAlign.LEFT to "Left",
                    BoardTextAlign.CENTER to "Center",
                    BoardTextAlign.RIGHT to "Right",
                ).forEach { (al, label) ->
                    InspectorChip(
                        label = label,
                        isSelected = values.textAlign == al,
                        onClick = { patch { copy(textAlign = al) } },
                    )
                }
            }
        }

        // Selection Actions (Arrange / Group / Duplicate / Lock / Delete)
        if (ui.selectionCount > 0uL) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = "Selection (${ui.selectionCount})",
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            Row(
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                ToolPaletteButton(
                    icon = ClarityIcon.BoardFront,
                    label = ClarityStrings.boardArrangeFront,
                    isSelected = false,
                    buttonSizeDp = 30,
                    onClick = { onCommand(BoardCommand.BringToFront) },
                )
                ToolPaletteButton(
                    icon = ClarityIcon.BoardBack,
                    label = ClarityStrings.boardArrangeBack,
                    isSelected = false,
                    buttonSizeDp = 30,
                    onClick = { onCommand(BoardCommand.SendToBack) },
                )
                ToolPaletteButton(
                    icon = if (ui.grouped) ClarityIcon.BoardUngroup else ClarityIcon.BoardGroup,
                    label = if (ui.grouped) ClarityStrings.boardUngroup else ClarityStrings.boardGroup,
                    isSelected = ui.grouped,
                    buttonSizeDp = 30,
                    onClick = {
                        onCommand(if (ui.grouped) BoardCommand.UngroupSelection else BoardCommand.GroupSelection)
                    },
                )
                ToolPaletteButton(
                    icon = ClarityIcon.BoardDuplicate,
                    label = ClarityStrings.boardDuplicate,
                    isSelected = false,
                    buttonSizeDp = 30,
                    onClick = { onCommand(BoardCommand.DuplicateSelection) },
                )
                ToolPaletteButton(
                    icon = ClarityIcon.BoardLock,
                    label = ClarityStrings.boardLock,
                    isSelected = ui.locked,
                    buttonSizeDp = 30,
                    onClick = { onCommand(BoardCommand.ToggleLockSelection) },
                )
                ToolPaletteButton(
                    icon = ClarityIcon.BoardDelete,
                    label = ClarityStrings.boardDelete,
                    isSelected = false,
                    buttonSizeDp = 30,
                    onClick = { onCommand(BoardCommand.DeleteSelection) },
                )
            }
        }

        // View aids: Show Grid / Snap to Objects / Draw with Finger (ClarityStrings keys)
        HorizontalDivider(color = colors.separator)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            InspectorChip(
                label = ClarityStrings.boardViewGrid,
                isSelected = ui.gridEnabled,
                onClick = { onCommand(BoardCommand.ToggleGrid) },
            )
            InspectorChip(
                label = ClarityStrings.boardViewSnap,
                isSelected = ui.snapEnabled,
                onClick = { onCommand(BoardCommand.ToggleSnap) },
            )
            InspectorChip(
                label = ClarityStrings.boardViewFingerDraw,
                isSelected = fingerDrawEnabled,
                onClick = { onToggleFingerDraw(!fingerDrawEnabled) },
            )
        }
    }
}

@Composable
private fun InspectorSectionHeader(
    title: String,
    isMixed: Boolean,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Text(
            text = title,
            style = type.badge.copy(fontWeight = FontWeight.SemiBold),
            color = colors.textSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (isMixed) {
            Text(
                text = ClarityStrings.boardStyleMixed,
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(colors.surfaceSelected)
                    .border(1.dp, colors.accent.copy(alpha = 0.55f), CircleShape)
                    .padding(horizontal = 6.dp, vertical = 1.dp),
            )
        }
    }
}

@Composable
private fun ColorSwatchButton(
    hex: String,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val isTransparent = hex.equals("transparent", ignoreCase = true)
    val fillColor = if (isTransparent) colors.surfaceCanvas else Color(parseBoardColor(hex, 0xFF0B7285.toInt()))
    // >= 3:1 outline against surfaceOverlay in both Light (#FFFFFF) and Dark (#2A2D33)
    val unselectedBorder = if (colors.isDark) Color(0xFF9AA3AD) else Color(0xFF6B7280)

    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(28.dp)
            .clip(CircleShape)
            .then(
                if (isSelected) {
                    // Distinct high-contrast textPrimary outer ring + 2 dp panel gap so active ring is
                    // unmistakable on every swatch color (including teal on Light and black on Dark)
                    Modifier
                        .border(2.dp, colors.textPrimary, CircleShape)
                        .padding(3.dp)
                } else {
                    Modifier.padding(2.dp)
                },
            )
            .clickable(onClick = onClick)
            .semantics {
                contentDescription = if (isTransparent) "Transparent" else hex
                selected = isSelected
            },
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(if (isSelected) 20.dp else 22.dp)
                .clip(CircleShape)
                .background(fillColor)
                .border(1.dp, unselectedBorder, CircleShape),
        ) {
            if (isTransparent) {
                Box(
                    modifier = Modifier
                        .width(13.dp)
                        .height(1.5.dp)
                        .background(colors.danger),
                )
            }
        }
    }
}

@Composable
private fun InspectorChip(
    label: String,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val chipShape = RoundedCornerShape(ClarityRadius.r6.dp)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .height(26.dp)
            .clip(chipShape)
            .background(if (isSelected) colors.surfaceSelected else colors.surfaceRaised)
            .border(
                width = 1.dp,
                color = if (isSelected) colors.accent.copy(alpha = 0.55f) else colors.separator,
                shape = chipShape,
            )
            .clickable(onClick = onClick)
            .semantics { selected = isSelected }
            .padding(horizontal = 8.dp),
    ) {
        Text(
            text = label,
            style = type.badge.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (isSelected) colors.textPrimary else colors.textSecondary,
            maxLines = 1,
        )
    }
}

@Composable
internal fun BoardReactionsSheetContent(
    onPickEmoji: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val emojis = listOf("👍", "❤️", "🎉", "🚀", "🔥", "👀", "💡", "✅")
    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
    ) {
        Text(text = ClarityStrings.boardReactions, style = type.title, color = colors.textPrimary)
        HorizontalDivider(color = colors.separator)
        Row(
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier.fillMaxWidth(),
        ) {
            emojis.forEach { emoji ->
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .background(colors.surfaceRaised)
                        .border(1.dp, colors.separator, CircleShape)
                        .clickable { onPickEmoji(emoji) },
                ) {
                    Text(text = emoji, style = type.title)
                }
            }
        }
        Spacer(Modifier.height(12.dp))
    }
}

@Composable
internal fun BoardTimerSheetContent(
    activeTimer: BoardTimer?,
    onStartTimer: (UInt) -> Unit,
    onCancelTimer: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
    ) {
        Text(text = ClarityStrings.boardTimer, style = type.title, color = colors.textPrimary)
        HorizontalDivider(color = colors.separator)
        Text(
            text = ClarityStrings.boardTimerHint,
            style = type.caption,
            color = colors.textSecondary,
        )
        if (activeTimer != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                    .background(colors.surfaceSelected)
                    .border(1.dp, colors.accent.copy(alpha = 0.55f), RoundedCornerShape(ClarityRadius.r10.dp))
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            ) {
                Text(
                    text = formatBoardTimer(activeTimer.remainingSeconds),
                    style = type.title,
                    color = colors.textPrimary,
                )
                TextButton(onClick = onCancelTimer) {
                    Text(
                        text = ClarityStrings.boardTimerCancel,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.danger,
                    )
                }
            }
        }
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            listOf(60u to "1m", 180u to "3m", 300u to "5m", 600u to "10m").forEach { (secs, label) ->
                OutlinedButton(
                    onClick = { onStartTimer(secs) },
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    Text(text = label, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold), color = colors.textPrimary)
                }
            }
        }
        if (activeTimer == null) {
            Button(
                onClick = { onStartTimer(300u) },
                colors = ButtonDefaults.buttonColors(containerColor = colors.accent, contentColor = colors.textOnAccent),
                shape = RoundedCornerShape(ClarityRadius.r10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(text = "${ClarityStrings.boardTimerStart} (5m)", style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
            }
        }
        Spacer(Modifier.height(12.dp))
    }
}

/**
 * Compact floating Find on Canvas bar (`WP-COLLAB-4b`):
 * - Positioned top-right below header, clear of floating Tool Palette & Style Inspector.
 * - `Enter` -> next hit, `Shift+Enter` -> prev hit, `Escape` -> dismiss.
 */
@Composable
internal fun FloatingBoardFindBar(
    query: String,
    hitCount: Int,
    activeIndex: Int,
    onQueryChange: (String) -> Unit,
    onPrevHit: () -> Unit,
    onNextHit: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    val focusRequester = remember { FocusRequester() }

    LaunchedEffect(Unit) {
        runCatching { focusRequester.requestFocus() }
    }

    val counterLabel = when {
        query.isBlank() -> ""
        hitCount == 0 -> "0 / 0"
        else -> "${(activeIndex.coerceIn(0, hitCount - 1)) + 1} / $hitCount"
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = modifier
            .width(276.dp)
            .shadow(6.dp, shape)
            .clip(shape)
            .background(colors.surfaceOverlay)
            .border(1.dp, colors.separator, shape)
            .padding(horizontal = 8.dp, vertical = 5.dp),
    ) {
        ClarityIconView(icon = ClarityIcon.ActionSearch, size = 15.dp, tint = colors.textSecondary)
        Box(
            contentAlignment = Alignment.CenterStart,
            modifier = Modifier.weight(1f),
        ) {
            if (query.isEmpty()) {
                Text(
                    text = ClarityStrings.boardFind,
                    style = type.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                textStyle = type.caption.copy(color = colors.textPrimary),
                cursorBrush = SolidColor(colors.accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { onNextHit() }),
                modifier = Modifier
                    .fillMaxWidth()
                    .focusRequester(focusRequester)
                    .onPreviewKeyEvent { ev ->
                        if (ev.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                        when {
                            ev.key == Key.Escape -> {
                                onDismiss()
                                true
                            }
                            ev.key == Key.Enter && ev.isShiftPressed -> {
                                onPrevHit()
                                true
                            }
                            ev.key == Key.Enter -> {
                                onNextHit()
                                true
                            }
                            else -> false
                        }
                    },
            )
        }
        if (counterLabel.isNotEmpty()) {
            Text(
                text = counterLabel,
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = if (hitCount > 0) colors.textPrimary else colors.textSecondary,
                maxLines = 1,
            )
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(26.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .alpha(if (hitCount > 0) 1f else 0.4f)
                .clickable(enabled = hitCount > 0, onClick = onPrevHit)
                .semantics { contentDescription = "Previous match" },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionChevronUp, size = 15.dp, tint = colors.textPrimary)
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(26.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .alpha(if (hitCount > 0) 1f else 0.4f)
                .clickable(enabled = hitCount > 0, onClick = onNextHit)
                .semantics { contentDescription = "Next match" },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionChevronDown, size = 15.dp, tint = colors.textPrimary)
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(26.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .clickable(onClick = onDismiss)
                .semantics { contentDescription = ClarityStrings.inspectorClose },
        ) {
            ClarityIconView(icon = ClarityIcon.ActionClose, size = 14.dp, tint = colors.textSecondary)
        }
    }
}
