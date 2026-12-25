// GENERATED FILE — DO NOT EDIT BY HAND.
// Source: design/tokens.json, design/strings.json, design/commands.json, design/icons.json
// Regenerate with: python3 scripts/gen-design-assets.py --write

pragma Singleton
import QtQuick 6.8

QtObject {
    id: root

    property bool dark: false
    property bool highContrast: false

    // Colors (note: accent foreground is named `textOnAccent`, never `onAccent`)
    readonly property color surfaceCanvas: dark ? (highContrast ? "#141619" : "#1C1E22") : (highContrast ? "#FFFFFF" : "#FFFFFF")
    readonly property color surfaceSidebar: dark ? (highContrast ? "#111316" : "#17191C") : (highContrast ? "#F3F5F7" : "#F3F5F7")
    readonly property color surfaceRail: dark ? (highContrast ? "#0D0F12" : "#131517") : (highContrast ? "#ECEFF2" : "#ECEFF2")
    readonly property color surfaceRaised: dark ? (highContrast ? "#22252A" : "#25282D") : (highContrast ? "#ECEFF2" : "#F1F3F6")
    readonly property color surfaceOverlay: dark ? (highContrast ? "#272A30" : "#2A2D33") : (highContrast ? "#FFFFFF" : "#FFFFFF")
    readonly property color surfaceHover: dark ? (highContrast ? Qt.rgba(1.0000, 1.0000, 1.0000, 0.1000) : Qt.rgba(1.0000, 1.0000, 1.0000, 0.0600)) : (highContrast ? Qt.rgba(0.0000, 0.0000, 0.0000, 0.0800) : Qt.rgba(0.0000, 0.0000, 0.0000, 0.0400))
    readonly property color surfacePressed: dark ? (highContrast ? Qt.rgba(1.0000, 1.0000, 1.0000, 0.1600) : Qt.rgba(1.0000, 1.0000, 1.0000, 0.1000)) : (highContrast ? Qt.rgba(0.0000, 0.0000, 0.0000, 0.1400) : Qt.rgba(0.0000, 0.0000, 0.0000, 0.0800))
    readonly property color surfaceSelected: dark ? (highContrast ? Qt.rgba(0.1804, 0.7686, 0.8549, 0.3200) : Qt.rgba(0.1804, 0.7686, 0.8549, 0.2400)) : (highContrast ? Qt.rgba(0.0431, 0.4471, 0.5216, 0.2200) : Qt.rgba(0.0431, 0.4471, 0.5216, 0.1400))
    readonly property color surfaceOwn: dark ? (highContrast ? "#191D21" : "#1F2327") : (highContrast ? "#F1F6F7" : "#F6F9FA")
    readonly property color surfaceStage: dark ? (highContrast ? "#0E0F11" : "#0E0F11") : (highContrast ? "#0E0F11" : "#0E0F11")
    readonly property color surfaceHud: dark ? (highContrast ? Qt.rgba(0.0784, 0.0863, 0.0980, 0.9000) : Qt.rgba(0.0784, 0.0863, 0.0980, 0.7800)) : (highContrast ? Qt.rgba(0.0784, 0.0863, 0.0980, 0.9000) : Qt.rgba(0.0784, 0.0863, 0.0980, 0.7800))
    readonly property color separator: dark ? (highContrast ? Qt.rgba(1.0000, 1.0000, 1.0000, 0.3000) : Qt.rgba(1.0000, 1.0000, 1.0000, 0.0900)) : (highContrast ? Qt.rgba(0.0000, 0.0000, 0.0000, 0.3000) : Qt.rgba(0.0000, 0.0000, 0.0000, 0.0900))
    readonly property color textPrimary: dark ? (highContrast ? "#FFFFFF" : "#F2F4F6") : (highContrast ? "#1A1D21" : "#1A1D21")
    readonly property color textSecondary: dark ? (highContrast ? "#F2F4F6" : "#A3ACB5") : (highContrast ? "#1A1D21" : "#5C6670")
    readonly property color textTertiary: dark ? (highContrast ? "#A3ACB5" : "#6F7882") : (highContrast ? "#5C6670" : "#8A939C")
    readonly property color accent: dark ? (highContrast ? "#5CE1F5" : "#2EC4DA") : (highContrast ? "#085968" : "#0B7285")
    readonly property color accentText: dark ? (highContrast ? "#5CE1F5" : "#5CE1F5") : (highContrast ? "#085968" : "#085968")
    readonly property color textOnAccent: dark ? (highContrast ? "#041E24" : "#062A31") : (highContrast ? "#FFFFFF" : "#FFFFFF")
    readonly property color brandCyan: dark ? (highContrast ? "#09BCD4" : "#09BCD4") : (highContrast ? "#09BCD4" : "#09BCD4")
    readonly property color success: dark ? (highContrast ? "#5CE8A5" : "#3DD68C") : (highContrast ? "#167A40" : "#1F9D55")
    readonly property color danger: dark ? (highContrast ? "#FF8A80" : "#FF6B60") : (highContrast ? "#B42318" : "#D92D20")
    readonly property color warning: dark ? (highContrast ? "#FFC44D" : "#FFB020") : (highContrast ? "#9E5E00" : "#C77700")
    readonly property color ai: dark ? (highContrast ? "#C7B2FF" : "#B197FC") : (highContrast ? "#5F3DC4" : "#7A4DD8")

    readonly property var avatarPalette: ["#0B7285", "#2B6CB0", "#2F855A", "#B7791F", "#C05621", "#C53030", "#6B46C1", "#B83280"]

    // Desktop Typography
    readonly property real fontSize_display: 22
    readonly property real lineHeight_display: 28
    readonly property int fontWeight_display: Font.DemiBold
    readonly property real fontSize_title: 15
    readonly property real lineHeight_title: 20
    readonly property int fontWeight_title: Font.DemiBold
    readonly property real fontSize_rowTitle: 13
    readonly property real lineHeight_rowTitle: 18
    readonly property int fontWeight_rowTitle: Font.DemiBold
    readonly property real fontSize_body: 14
    readonly property real lineHeight_body: 20
    readonly property int fontWeight_body: Font.Normal
    readonly property real fontSize_bodySmall: 13
    readonly property real lineHeight_bodySmall: 18
    readonly property int fontWeight_bodySmall: Font.Normal
    readonly property real fontSize_secondary: 12
    readonly property real lineHeight_secondary: 16
    readonly property int fontWeight_secondary: Font.Normal
    readonly property real fontSize_caption: 11
    readonly property real lineHeight_caption: 14
    readonly property int fontWeight_caption: Font.Medium
    readonly property real fontSize_badge: 10.5
    readonly property real lineHeight_badge: 14
    readonly property int fontWeight_badge: Font.DemiBold
    readonly property real fontSize_mono: 12.5
    readonly property real lineHeight_mono: 18
    readonly property int fontWeight_mono: Font.Normal
    readonly property real fontSize_docBody: 15
    readonly property real lineHeight_docBody: 24
    readonly property int fontWeight_docBody: Font.Normal
    readonly property real fontSize_docH1: 24
    readonly property real lineHeight_docH1: 32
    readonly property int fontWeight_docH1: Font.DemiBold
    readonly property real fontSize_docH2: 19
    readonly property real lineHeight_docH2: 26
    readonly property int fontWeight_docH2: Font.DemiBold
    readonly property real fontSize_docH3: 16
    readonly property real lineHeight_docH3: 24
    readonly property int fontWeight_docH3: Font.DemiBold
    readonly property real fontSize_docH4: 15
    readonly property real lineHeight_docH4: 24
    readonly property int fontWeight_docH4: Font.DemiBold
    readonly property real fontSize_docCode: 13
    readonly property real lineHeight_docCode: 20
    readonly property int fontWeight_docCode: Font.Normal

    // Spacing
    readonly property real space_s2: 2
    readonly property real space_s4: 4
    readonly property real space_s8: 8
    readonly property real space_s12: 12
    readonly property real space_s16: 16
    readonly property real space_s20: 20
    readonly property real space_s24: 24
    readonly property real space_s32: 32

    // Radii
    readonly property real radius_r4: 4
    readonly property real radius_r6: 6
    readonly property real radius_r10: 10
    readonly property real radius_r14: 14
    readonly property real radius_r20: 20
    readonly property real radius_capsule: 9999

    // Avatars
    readonly property real avatar_inline: 20
    readonly property real avatar_compact: 28
    readonly property real avatar_message: 36
    readonly property real avatar_list: 44
    readonly property real avatar_info: 72
    readonly property real avatar_hero: 96

    // Layout
    readonly property real layout_railWidth: 64
    readonly property real layout_sidebarMinWidth: 280
    readonly property real layout_sidebarDefaultWidth: 300
    readonly property real layout_sidebarMaxWidth: 360
    readonly property real layout_inspectorMinWidth: 300
    readonly property real layout_inspectorDefaultWidth: 340
    readonly property real layout_inspectorMaxWidth: 420
    readonly property real layout_headerHeight: 52
    readonly property real layout_timelineHorizontalPadding: 20
    readonly property real layout_timelineParagraphGap: 4
    readonly property real layout_timelineBurstGapDesktop: 8
    readonly property real layout_timelineBurstGapMobile: 10
    readonly property real layout_timelineTurnGapDesktop: 16
    readonly property real layout_timelineTurnGapMobile: 20
    readonly property real layout_timelineOwnPanelPaddingDesktop: 8
    readonly property real layout_timelineOwnPanelPaddingMobile: 10
    readonly property real layout_timelineOwnPanelBleed: 8
    readonly property real layout_textMeasure: 680
    readonly property real layout_mediaMaxWidth: 420
    readonly property real layout_mediaMaxHeight: 320
    readonly property real layout_rowGutter: 16
    readonly property real layout_reactionPillHeight: 26
    readonly property real layout_reactionPopoverWidth: 300
    readonly property real layout_reactionPopoverTabHeight: 44
    readonly property real layout_reactionPopoverRowHeight: 40
    readonly property real layout_reactionPopoverMinRows: 3
    readonly property real layout_reactionPopoverMaxRows: 8
    readonly property real layout_hoverToolbarWidth: 200
    readonly property real layout_hoverToolbarHeight: 32
    readonly property real layout_docBannerHeight: 36
    readonly property real layout_boardPaletteButton: 36
    readonly property real layout_boardInspectorWidth: 232
    readonly property real layout_boardMinimapWidth: 176
    readonly property real layout_boardMinimapHeight: 110
    readonly property real layout_boardHandleSize: 8

    // Elevation
    readonly property color shadowColor_e1: Qt.rgba(0.0000, 0.0000, 0.0000, 0.1000)
    readonly property real shadowBlur_e1: 6
    readonly property real shadowOffsetY_e1: 2
    readonly property color shadowColor_e2: Qt.rgba(0.0000, 0.0000, 0.0000, 0.1800)
    readonly property real shadowBlur_e2: 24
    readonly property real shadowOffsetY_e2: 10
    readonly property color shadowColor_e3: Qt.rgba(0.0000, 0.0000, 0.0000, 0.3500)
    readonly property real shadowBlur_e3: 30
    readonly property real shadowOffsetY_e3: 12

    // Motion
    readonly property int motion_fastMs: 120
    readonly property int motion_standardMs: 200
    readonly property real motion_springResponse: 0.3
    readonly property real motion_springDamping: 0.8
    readonly property int motion_hoverToolbarShowMs: 80
    readonly property int motion_hoverToolbarExitGraceMs: 120
    readonly property int motion_reactionTooltipDelayMs: 400
    readonly property int motion_lightboxHudAutoHideMs: 2500
    readonly property int motion_cursorLerpMs: 80
    readonly property int motion_cameraFlyMs: 320
    readonly property int motion_reactionLifetimeMs: 1800
    readonly property int motion_caretLabelHoldMs: 2000
}
