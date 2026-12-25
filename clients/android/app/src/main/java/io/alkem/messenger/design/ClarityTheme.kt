package io.alkem.messenger.design

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.sp
import uniffi.alkemio_ffi.FfiAppearancePreference

@Immutable
data class ClarityPalette(
    val isDark: Boolean,
    val isHighContrast: Boolean,
    val surfaceCanvas: Color,
    val surfaceSidebar: Color,
    val surfaceRail: Color,
    val surfaceRaised: Color,
    val surfaceOverlay: Color,
    val surfaceHover: Color,
    val surfacePressed: Color,
    val surfaceSelected: Color,
    val surfaceOwn: Color,
    val surfaceStage: Color,
    val surfaceHud: Color,
    val separator: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val textTertiary: Color,
    val accent: Color,
    val accentText: Color,
    val textOnAccent: Color,
    val brandCyan: Color,
    val success: Color,
    val danger: Color,
    val warning: Color,
    val ai: Color,
) {
    companion object {
        val Light = ClarityPalette(
            isDark = false,
            isHighContrast = false,
            surfaceCanvas = Color(ClarityColors.Light.surfaceCanvas),
            surfaceSidebar = Color(ClarityColors.Light.surfaceSidebar),
            surfaceRail = Color(ClarityColors.Light.surfaceRail),
            surfaceRaised = Color(ClarityColors.Light.surfaceRaised),
            surfaceOverlay = Color(ClarityColors.Light.surfaceOverlay),
            surfaceHover = Color(ClarityColors.Light.surfaceHover),
            surfacePressed = Color(ClarityColors.Light.surfacePressed),
            surfaceSelected = Color(ClarityColors.Light.surfaceSelected),
            surfaceOwn = Color(ClarityColors.Light.surfaceOwn),
            surfaceStage = Color(ClarityColors.Light.surfaceStage),
            surfaceHud = Color(ClarityColors.Light.surfaceHud),
            separator = Color(ClarityColors.Light.separator),
            textPrimary = Color(ClarityColors.Light.textPrimary),
            textSecondary = Color(ClarityColors.Light.textSecondary),
            textTertiary = Color(ClarityColors.Light.textTertiary),
            accent = Color(ClarityColors.Light.accent),
            accentText = Color(ClarityColors.Light.accentText),
            textOnAccent = Color(ClarityColors.Light.textOnAccent),
            brandCyan = Color(ClarityColors.Light.brandCyan),
            success = Color(ClarityColors.Light.success),
            danger = Color(ClarityColors.Light.danger),
            warning = Color(ClarityColors.Light.warning),
            ai = Color(ClarityColors.Light.ai),
        )

        val Dark = ClarityPalette(
            isDark = true,
            isHighContrast = false,
            surfaceCanvas = Color(ClarityColors.Dark.surfaceCanvas),
            surfaceSidebar = Color(ClarityColors.Dark.surfaceSidebar),
            surfaceRail = Color(ClarityColors.Dark.surfaceRail),
            surfaceRaised = Color(ClarityColors.Dark.surfaceRaised),
            surfaceOverlay = Color(ClarityColors.Dark.surfaceOverlay),
            surfaceHover = Color(ClarityColors.Dark.surfaceHover),
            surfacePressed = Color(ClarityColors.Dark.surfacePressed),
            surfaceSelected = Color(ClarityColors.Dark.surfaceSelected),
            surfaceOwn = Color(ClarityColors.Dark.surfaceOwn),
            surfaceStage = Color(ClarityColors.Dark.surfaceStage),
            surfaceHud = Color(ClarityColors.Dark.surfaceHud),
            separator = Color(ClarityColors.Dark.separator),
            textPrimary = Color(ClarityColors.Dark.textPrimary),
            textSecondary = Color(ClarityColors.Dark.textSecondary),
            textTertiary = Color(ClarityColors.Dark.textTertiary),
            accent = Color(ClarityColors.Dark.accent),
            accentText = Color(ClarityColors.Dark.accentText),
            textOnAccent = Color(ClarityColors.Dark.textOnAccent),
            brandCyan = Color(ClarityColors.Dark.brandCyan),
            success = Color(ClarityColors.Dark.success),
            danger = Color(ClarityColors.Dark.danger),
            warning = Color(ClarityColors.Dark.warning),
            ai = Color(ClarityColors.Dark.ai),
        )

        val HighContrastLight = ClarityPalette(
            isDark = false,
            isHighContrast = true,
            surfaceCanvas = Color(ClarityColors.HighContrastLight.surfaceCanvas),
            surfaceSidebar = Color(ClarityColors.HighContrastLight.surfaceSidebar),
            surfaceRail = Color(ClarityColors.HighContrastLight.surfaceRail),
            surfaceRaised = Color(ClarityColors.HighContrastLight.surfaceRaised),
            surfaceOverlay = Color(ClarityColors.HighContrastLight.surfaceOverlay),
            surfaceHover = Color(ClarityColors.HighContrastLight.surfaceHover),
            surfacePressed = Color(ClarityColors.HighContrastLight.surfacePressed),
            surfaceSelected = Color(ClarityColors.HighContrastLight.surfaceSelected),
            surfaceOwn = Color(ClarityColors.HighContrastLight.surfaceOwn),
            surfaceStage = Color(ClarityColors.HighContrastLight.surfaceStage),
            surfaceHud = Color(ClarityColors.HighContrastLight.surfaceHud),
            separator = Color(ClarityColors.HighContrastLight.separator),
            textPrimary = Color(ClarityColors.HighContrastLight.textPrimary),
            textSecondary = Color(ClarityColors.HighContrastLight.textSecondary),
            textTertiary = Color(ClarityColors.HighContrastLight.textTertiary),
            accent = Color(ClarityColors.HighContrastLight.accent),
            accentText = Color(ClarityColors.HighContrastLight.accentText),
            textOnAccent = Color(ClarityColors.HighContrastLight.textOnAccent),
            brandCyan = Color(ClarityColors.HighContrastLight.brandCyan),
            success = Color(ClarityColors.HighContrastLight.success),
            danger = Color(ClarityColors.HighContrastLight.danger),
            warning = Color(ClarityColors.HighContrastLight.warning),
            ai = Color(ClarityColors.HighContrastLight.ai),
        )

        val HighContrastDark = ClarityPalette(
            isDark = true,
            isHighContrast = true,
            surfaceCanvas = Color(ClarityColors.HighContrastDark.surfaceCanvas),
            surfaceSidebar = Color(ClarityColors.HighContrastDark.surfaceSidebar),
            surfaceRail = Color(ClarityColors.HighContrastDark.surfaceRail),
            surfaceRaised = Color(ClarityColors.HighContrastDark.surfaceRaised),
            surfaceOverlay = Color(ClarityColors.HighContrastDark.surfaceOverlay),
            surfaceHover = Color(ClarityColors.HighContrastDark.surfaceHover),
            surfacePressed = Color(ClarityColors.HighContrastDark.surfacePressed),
            surfaceSelected = Color(ClarityColors.HighContrastDark.surfaceSelected),
            surfaceOwn = Color(ClarityColors.HighContrastDark.surfaceOwn),
            surfaceStage = Color(ClarityColors.HighContrastDark.surfaceStage),
            surfaceHud = Color(ClarityColors.HighContrastDark.surfaceHud),
            separator = Color(ClarityColors.HighContrastDark.separator),
            textPrimary = Color(ClarityColors.HighContrastDark.textPrimary),
            textSecondary = Color(ClarityColors.HighContrastDark.textSecondary),
            textTertiary = Color(ClarityColors.HighContrastDark.textTertiary),
            accent = Color(ClarityColors.HighContrastDark.accent),
            accentText = Color(ClarityColors.HighContrastDark.accentText),
            textOnAccent = Color(ClarityColors.HighContrastDark.textOnAccent),
            brandCyan = Color(ClarityColors.HighContrastDark.brandCyan),
            success = Color(ClarityColors.HighContrastDark.success),
            danger = Color(ClarityColors.HighContrastDark.danger),
            warning = Color(ClarityColors.HighContrastDark.warning),
            ai = Color(ClarityColors.HighContrastDark.ai),
        )

        fun resolve(isDark: Boolean, highContrast: Boolean): ClarityPalette = when {
            isDark && highContrast -> HighContrastDark
            isDark -> Dark
            highContrast -> HighContrastLight
            else -> Light
        }
    }
}

@Immutable
data class ClarityTypeScale(
    val display: TextStyle,
    val title: TextStyle,
    val rowTitle: TextStyle,
    val body: TextStyle,
    val bodySmall: TextStyle,
    val secondary: TextStyle,
    val caption: TextStyle,
    val badge: TextStyle,
    val mono: TextStyle,
    val docBody: TextStyle,
    val docH1: TextStyle,
    val docH2: TextStyle,
    val docH3: TextStyle,
    val docH4: TextStyle,
    val docCode: TextStyle,
) {
    companion object {
        private fun ClarityTypeToken.toTextStyle(): TextStyle = TextStyle(
            fontSize = sizeSp.sp,
            lineHeight = lineHeightSp.sp,
            lineHeightStyle = LineHeightStyle(
                alignment = LineHeightStyle.Alignment.Center,
                trim = LineHeightStyle.Trim.None,
            ),
            fontWeight = FontWeight(weight),
            fontFamily = if (monospaced) FontFamily.Monospace else FontFamily.Default,
            fontFeatureSettings = if (monospacedDigits) "tnum" else null,
        )

        val Mobile = ClarityTypeScale(
            display = ClarityTypography.Mobile.display.toTextStyle(),
            title = ClarityTypography.Mobile.title.toTextStyle(),
            rowTitle = ClarityTypography.Mobile.rowTitle.toTextStyle(),
            body = ClarityTypography.Mobile.body.toTextStyle(),
            bodySmall = ClarityTypography.Mobile.bodySmall.toTextStyle(),
            secondary = ClarityTypography.Mobile.secondary.toTextStyle(),
            caption = ClarityTypography.Mobile.caption.toTextStyle(),
            badge = ClarityTypography.Mobile.badge.toTextStyle(),
            mono = ClarityTypography.Mobile.mono.toTextStyle(),
            docBody = ClarityTypography.Mobile.docBody.toTextStyle(),
            docH1 = ClarityTypography.Mobile.docH1.toTextStyle(),
            docH2 = ClarityTypography.Mobile.docH2.toTextStyle(),
            docH3 = ClarityTypography.Mobile.docH3.toTextStyle(),
            docH4 = ClarityTypography.Mobile.docH4.toTextStyle(),
            docCode = ClarityTypography.Mobile.docCode.toTextStyle(),
        )

        val Desktop = ClarityTypeScale(
            display = ClarityTypography.Desktop.display.toTextStyle(),
            title = ClarityTypography.Desktop.title.toTextStyle(),
            rowTitle = ClarityTypography.Desktop.rowTitle.toTextStyle(),
            body = ClarityTypography.Desktop.body.toTextStyle(),
            bodySmall = ClarityTypography.Desktop.bodySmall.toTextStyle(),
            secondary = ClarityTypography.Desktop.secondary.toTextStyle(),
            caption = ClarityTypography.Desktop.caption.toTextStyle(),
            badge = ClarityTypography.Desktop.badge.toTextStyle(),
            mono = ClarityTypography.Desktop.mono.toTextStyle(),
            docBody = ClarityTypography.Desktop.docBody.toTextStyle(),
            docH1 = ClarityTypography.Desktop.docH1.toTextStyle(),
            docH2 = ClarityTypography.Desktop.docH2.toTextStyle(),
            docH3 = ClarityTypography.Desktop.docH3.toTextStyle(),
            docH4 = ClarityTypography.Desktop.docH4.toTextStyle(),
            docCode = ClarityTypography.Desktop.docCode.toTextStyle(),
        )
    }
}

val LocalClarityPalette = staticCompositionLocalOf { ClarityPalette.Light }
val LocalClarityType = staticCompositionLocalOf { ClarityTypeScale.Mobile }

object ClarityTheme {
    val colors: ClarityPalette
        @Composable
        @ReadOnlyComposable
        get() = LocalClarityPalette.current

    val typography: ClarityTypeScale
        @Composable
        @ReadOnlyComposable
        get() = LocalClarityType.current
}

fun avatarPaletteColor(colorIndex: UByte): Color {
    val palette = ClarityColors.avatarPalette
    val idx = (colorIndex.toInt() and 0xFF) % palette.size
    return Color(palette[idx])
}

@Composable
fun AlkemioClarityTheme(
    appearance: FfiAppearancePreference = FfiAppearancePreference.SYSTEM,
    highContrast: Boolean = false,
    useMobileTypography: Boolean = true,
    content: @Composable () -> Unit,
) {
    val systemDark = isSystemInDarkTheme()
    val isDark = when (appearance) {
        FfiAppearancePreference.SYSTEM -> systemDark
        FfiAppearancePreference.LIGHT -> false
        FfiAppearancePreference.DARK -> true
    }
    val palette = ClarityPalette.resolve(isDark = isDark, highContrast = highContrast)
    val typeScale = if (useMobileTypography) ClarityTypeScale.Mobile else ClarityTypeScale.Desktop

    val materialColors = if (isDark) {
        darkColorScheme(
            primary = palette.accent,
            onPrimary = palette.textOnAccent,
            secondary = palette.brandCyan,
            onSecondary = palette.textOnAccent,
            background = palette.surfaceCanvas,
            onBackground = palette.textPrimary,
            surface = palette.surfaceCanvas,
            onSurface = palette.textPrimary,
            surfaceVariant = palette.surfaceRaised,
            onSurfaceVariant = palette.textSecondary,
            outline = palette.separator,
            outlineVariant = palette.separator,
            error = palette.danger,
            onError = Color.White,
        )
    } else {
        lightColorScheme(
            primary = palette.accent,
            onPrimary = palette.textOnAccent,
            secondary = palette.brandCyan,
            onSecondary = Color.White,
            background = palette.surfaceCanvas,
            onBackground = palette.textPrimary,
            surface = palette.surfaceCanvas,
            onSurface = palette.textPrimary,
            surfaceVariant = palette.surfaceRaised,
            onSurfaceVariant = palette.textSecondary,
            outline = palette.separator,
            outlineVariant = palette.separator,
            error = palette.danger,
            onError = Color.White,
        )
    }

    val materialTypography = Typography(
        headlineMedium = typeScale.display,
        titleLarge = typeScale.title,
        titleMedium = typeScale.rowTitle,
        bodyLarge = typeScale.body,
        bodyMedium = typeScale.bodySmall,
        bodySmall = typeScale.secondary,
        labelMedium = typeScale.caption,
        labelSmall = typeScale.badge,
    )

    CompositionLocalProvider(
        LocalClarityPalette provides palette,
        LocalClarityType provides typeScale,
    ) {
        MaterialTheme(
            colorScheme = materialColors,
            typography = materialTypography,
            content = content,
        )
    }
}
