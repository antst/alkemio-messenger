pragma Singleton
import QtQuick 6.8

// Thin Qt runtime helpers complementing the generated `ClarityTokens`, `ClarityStrings`,
// `ClarityCommands`, and `ClarityIcons` singletons (zero duplicated color/size literals).
QtObject {
    property bool reducedMotion: false

    readonly property int fastMs: reducedMotion ? 0 : ClarityTokens.motion_fastMs
    readonly property int standardMs: reducedMotion ? 0 : ClarityTokens.motion_standardMs

    function hairline(dpr) {
        return 1.0 / Math.max(1.0, dpr || 1.0)
    }

    function avatarColor(index) {
        const pal = ClarityTokens.avatarPalette
        const len = pal.length
        const i = ((index % len) + len) % len
        return pal[i]
    }
}
