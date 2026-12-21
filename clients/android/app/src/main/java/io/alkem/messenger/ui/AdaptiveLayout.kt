package io.alkem.messenger.ui

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.alkem.messenger.design.ClarityLayout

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
    }
}
