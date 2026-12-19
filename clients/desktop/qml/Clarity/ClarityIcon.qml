import QtQuick
import QtQuick.Effects

// Crisp SVG icon renderer ready for bundled Lucide SVGs (`resources/icons/lucide/<name>.svg`),
// falling back to a clean geometric/Unicode glyph before Slice 2 drops the SVG pack.
Item {
    id: root

    property string name: ""
    property string svgSource: ""
    property color color: Clarity.textSecondary
    property int size: 16

    implicitWidth: size
    implicitHeight: size

    readonly property var fallbackGlyphs: ({
        "message-square": "💬",
        "search": "⌕",
        "square-pen": "✎",
        "phone": "📞",
        "video": "📹",
        "info": "ⓘ",
        "x": "✕",
        "plus": "+",
        "send": "➤",
        "smile": "☺",
        "pin": "📌",
        "bell-off": "🔕",
        "sun": "☀",
        "moon": "☾",
        "globe": "🌐",
        "settings": "⚙",
        "chevron-right": "›",
        "reply": "↩",
        "more-horizontal": "···"
    })

    Image {
        id: svgImg
        anchors.fill: parent
        visible: root.svgSource.length > 0 && status === Image.Ready
        source: root.svgSource
        sourceSize.width: Math.round(root.size * Screen.devicePixelRatio)
        sourceSize.height: Math.round(root.size * Screen.devicePixelRatio)
        smooth: true
        mipmap: true
    }

    MultiEffect {
        anchors.fill: svgImg
        source: svgImg
        visible: svgImg.visible
        colorization: 1.0
        colorizationColor: root.color
    }

    Text {
        anchors.centerIn: parent
        visible: !svgImg.visible
        text: root.fallbackGlyphs[root.name] || "•"
        color: root.color
        font.pixelSize: Math.max(11, Math.round(root.size * 0.85))
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}
