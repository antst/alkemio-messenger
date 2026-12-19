import QtQuick 6.8

// Crisp vector Lucide SVG icon backed by `LucideIconProvider` (`image://alkemio-icon/`)
// reading canonical SVGs from `:/Alkemio/icons/lucide/*.svg` via `ClarityIcons.*`.
Image {
    id: root

    // Pass any `ClarityIcons.*` URL (e.g. `ClarityIcons.navChats`, `ClarityIcons.actionSearch`).
    property string iconUrl: ""
    property color color: ClarityTokens.textSecondary
    property int size: 16

    width: size
    height: size
    fillMode: Image.PreserveAspectFit
    smooth: true
    asynchronous: false

    sourceSize.width: Math.max(1, Math.round(size * Screen.devicePixelRatio))
    sourceSize.height: Math.max(1, Math.round(size * Screen.devicePixelRatio))

    source: iconUrl.length > 0
            ? ("image://alkemio-icon/" + iconUrl + "?color=" + encodeURIComponent(color.toString()))
            : ""
}
