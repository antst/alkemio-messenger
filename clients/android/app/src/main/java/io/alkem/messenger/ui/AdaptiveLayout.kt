package io.alkem.messenger.ui

import android.content.Context
import android.os.Build
import android.view.WindowManager
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.MutableIntState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.alkem.messenger.design.ClarityLayout
import kotlin.math.min

/**
 * Counts currently focused text inputs inside the adaptive workspace so root hardware-keyboard
 * triage shortcuts (`J`/`K`/`M`/`Enter`/`Esc`) never steal typing from search or composer fields.
 */
val LocalTextInputFocusCount = compositionLocalOf<MutableIntState?> { null }

fun Modifier.trackTextInputFocus(): Modifier = composed {
    val counter = LocalTextInputFocusCount.current
    var counted by remember { mutableStateOf(false) }
    DisposableEffect(counter) {
        onDispose {
            if (counted && counter != null) {
                counter.intValue = (counter.intValue - 1).coerceAtLeast(0)
                counted = false
            }
        }
    }
    onFocusChanged { state ->
        if (counter == null) return@onFocusChanged
        if (state.isFocused && !counted) {
            counter.intValue += 1
            counted = true
        } else if (!state.isFocused && counted) {
            counter.intValue = (counter.intValue - 1).coerceAtLeast(0)
            counted = false
        }
    }
}

/**
 * Adaptive Clarity layout breakpoints locked from real phone & tablet dogfooding:
 * - [Compact] (`< 600 dp`): 3-tab bottom bar (`Chats` | `Activity` | `Settings`), bottom bar
 *   hidden inside pushed chat, single-column phone Settings, full-width bottom sheets.
 * - [Medium] (`600..1099 dp`): `64 dp` left rail + chat list + chat + slide-over Inspector scrim.
 * - [Wide] (`>= 1100 dp`): `64 dp` left rail + chat list + chat + docked 3rd-column Inspector +
 *   hardware keyboard shortcuts (`Ctrl+K`, `Ctrl+,`).
 */
enum class ClarityBreakpoint {
    Compact,
    Medium,
    Wide,
    ;

    val isCompact: Boolean get() = this == Compact
    val railWidth: Dp get() = if (this == Compact) 0.dp else ClarityLayout.railWidth.dp
    val usesSlideOverInspector: Boolean get() = this == Medium
    val usesDockedInspector: Boolean get() = this == Wide

    /** ADR-0016: Wide tablet (`>= 840 dp`) renders 3-pane Activity master-detail (`Rail | List | Detail`). */
    fun usesMasterDetailActivity(totalWidthDp: Dp): Boolean = totalWidthDp >= ACTIVITY_MASTER_DETAIL_MIN_DP.dp

    fun sidebarWidth(totalWidthDp: Dp): Dp = when (this) {
        Compact -> 0.dp
        Medium -> if (totalWidthDp < 840.dp) 300.dp else 320.dp
        Wide -> 320.dp
    }

    val chatRowHeight: Dp get() = if (this == Compact) 72.dp else 60.dp
    val chatRowAvatarSize: Dp get() = if (this == Compact) 52.dp else 44.dp

    val timelineBurstGap: Dp
        get() = if (this == Compact) {
            ClarityLayout.timelineBurstGapMobile.dp
        } else {
            ClarityLayout.timelineBurstGapDesktop.dp
        }

    val timelineTurnGap: Dp
        get() = if (this == Compact) {
            ClarityLayout.timelineTurnGapMobile.dp
        } else {
            ClarityLayout.timelineTurnGapDesktop.dp
        }

    val timelineOwnPanelPadding: Dp
        get() = if (this == Compact) {
            ClarityLayout.timelineOwnPanelPaddingMobile.dp
        } else {
            ClarityLayout.timelineOwnPanelPaddingDesktop.dp
        }

    companion object {
        const val MEDIUM_MIN_WIDTH_DP = 600
        const val ACTIVITY_MASTER_DETAIL_MIN_DP = 840
        const val WIDE_MIN_WIDTH_DP = 1100

        fun fromWidthDp(widthDp: Int): ClarityBreakpoint = when {
            widthDp < MEDIUM_MIN_WIDTH_DP -> Compact
            widthDp < WIDE_MIN_WIDTH_DP -> Medium
            else -> Wide
        }

        fun fromWidth(width: Dp): ClarityBreakpoint = fromWidthDp(width.value.toInt())

        /**
         * ADR-0014 device-class check: uses maximum display window bounds (API 30+) so tablets
         * remain editable even when resized into split-screen multi-window (< 600 dp current width),
         * while phones (`< 600 dp` smallest display dimension) stay strictly view-only.
         */
        fun isTabletDeviceClass(context: Context): Boolean {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val wm = context.getSystemService(WindowManager::class.java)
                val bounds = wm?.maximumWindowMetrics?.bounds
                val density = context.resources.displayMetrics.density
                if (bounds != null && !bounds.isEmpty && density > 0f) {
                    val smallestDp = min(bounds.width(), bounds.height()) / density
                    return smallestDp >= MEDIUM_MIN_WIDTH_DP
                }
            }
            return context.resources.configuration.smallestScreenWidthDp >= MEDIUM_MIN_WIDTH_DP
        }
    }
}
