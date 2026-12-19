pragma Singleton
import QtQuick

// Temporary Clarity design-token singleton matching the Slice 2 generator contract
// (`scripts/gen-design-assets.py` from `design/tokens.json` replaces this 1:1).
QtObject {
    id: root

    property bool darkMode: false
    property bool highContrast: false
    property bool reducedMotion: false

    // Surfaces (Alkemio Clarity §7.2 — solid cross-platform tokens)
    readonly property color surfaceCanvas:   darkMode ? "#1C1E22" : "#FFFFFF"
    readonly property color surfaceSidebar:  darkMode ? "#17191C" : "#F3F5F7"
    readonly property color surfaceRail:     darkMode ? "#131517" : "#ECEFF2"
    readonly property color surfaceRaised:   darkMode ? "#25282D" : "#F1F3F6"
    readonly property color surfaceOverlay:  darkMode ? "#2A2D33" : "#FFFFFF"
    readonly property color surfaceHover:    darkMode ? Qt.rgba(1, 1, 1, 0.06) : Qt.rgba(0, 0, 0, 0.04)
    readonly property color surfacePressed:  darkMode ? Qt.rgba(1, 1, 1, 0.10) : Qt.rgba(0, 0, 0, 0.08)
    readonly property color surfaceSelected: darkMode ? Qt.rgba(46/255, 196/255, 218/255, 0.24)
                                                      : Qt.rgba(11/255, 114/255, 133/255, 0.14)
    readonly property color surfaceStage:    "#0E0F11"
    readonly property color surfaceHud:      Qt.rgba(20/255, 22/255, 25/255, 0.78)
    readonly property color separator:       highContrast
                                                ? (darkMode ? Qt.rgba(1, 1, 1, 0.30) : Qt.rgba(0, 0, 0, 0.30))
                                                : (darkMode ? Qt.rgba(1, 1, 1, 0.09) : Qt.rgba(0, 0, 0, 0.09))

    // Text
    readonly property color textPrimary:     darkMode ? "#F2F4F6" : "#1A1D21"
    readonly property color textSecondary:   highContrast ? textPrimary : (darkMode ? "#A3ACB5" : "#5C6670")
    readonly property color textTertiary:    darkMode ? "#6F7882" : "#8A939C"

    // Brand & Semantic Status
    // Note: QML reserves `on<Uppercase>` for signal handlers, so use `textOnAccent` (never `onAccent`).
    readonly property color accent:          darkMode ? "#2EC4DA" : "#0B7285"
    readonly property color textOnAccent:    darkMode ? "#062A31" : "#FFFFFF"
    readonly property color brandCyan:       "#09BCD4"
    readonly property color success:         darkMode ? "#3DD68C" : "#1F9D55"
    readonly property color danger:          darkMode ? "#FF6B60" : "#D92D20"
    readonly property color warning:         darkMode ? "#FFB020" : "#C77700"
    readonly property color ai:              darkMode ? "#B197FC" : "#7A4DD8"

    // Deterministic 8-color avatar palette matching `alkemio-domain::avatar::AVATAR_PALETTE_SIZE`
    readonly property var avatarPalette: [
        "#0B7285", "#2B6CB0", "#2F855A", "#B7791F",
        "#C53030", "#6B46C1", "#B83280", "#4A5568"
    ]

    function avatarColor(index) {
        const len = avatarPalette.length
        const i = ((index % len) + len) % len
        return avatarPalette[i]
    }

    // Spacing (4 px grid)
    readonly property int s2:  2
    readonly property int s4:  4
    readonly property int s8:  8
    readonly property int s12: 12
    readonly property int s16: 16
    readonly property int s20: 20
    readonly property int s24: 24
    readonly property int s32: 32

    // Radii
    readonly property int r4:  4
    readonly property int r6:  6
    readonly property int r10: 10
    readonly property int r14: 14
    readonly property int r20: 20

    // Avatars
    readonly property int avatarInline:  20
    readonly property int avatarCompact: 28
    readonly property int avatarMessage: 36
    readonly property int avatarList:    44
    readonly property int avatarInfo:    72
    readonly property int avatarHero:    96

    // Layout constants
    readonly property int railWidth:             64
    readonly property int sidebarMinWidth:       280
    readonly property int sidebarDefaultWidth:   300
    readonly property int sidebarMaxWidth:       360
    readonly property int inspectorMinWidth:     300
    readonly property int inspectorDefaultWidth: 340
    readonly property int inspectorMaxWidth:     420
    readonly property int headerHeight:          52
    readonly property int textMeasure:           680
    readonly property int mediaMaxWidth:         420
    readonly property int mediaMaxHeight:        320
    readonly property int rowGutter:             16

    // Typography (pixelSize + explicit line heights)
    readonly property real fontDisplaySize:   22
    readonly property real fontTitleSize:     15
    readonly property real fontRowTitleSize:  13
    readonly property real fontBodySize:      14
    readonly property real fontBodyLineHeight: 20
    readonly property real fontBodySmallSize: 13
    readonly property real fontSecondarySize: 12
    readonly property real fontCaptionSize:   11
    readonly property real fontBadgeSize:     10.5
    readonly property real fontMonoSize:      12.5

    // Motion
    readonly property int fastMs:     reducedMotion ? 0 : 120
    readonly property int standardMs: reducedMotion ? 0 : 200
    readonly property int springMs:   reducedMotion ? 0 : 300

    function hairline(dpr) {
        return 1.0 / Math.max(1.0, dpr || 1.0)
    }
}
