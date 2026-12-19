import QtQuick
import QtQuick.Effects

// Clarity surface container with hairline 1-device-pixel border and optional elevation (0|1|2|3).
Item {
    id: root

    property color surfaceColor: Clarity.surfaceRaised
    property int cornerRadius: Clarity.r10
    property int elevation: 0
    property bool showBorder: true
    default property alias contentData: body.data

    implicitWidth: body.implicitWidth
    implicitHeight: body.implicitHeight

    Rectangle {
        id: shadowSource
        anchors.fill: parent
        radius: root.cornerRadius
        color: root.surfaceColor
        visible: root.elevation === 0
        border.width: root.showBorder ? Clarity.hairline(Screen.devicePixelRatio) : 0
        border.color: Clarity.separator
    }

    MultiEffect {
        anchors.fill: shadowSource
        source: shadowSource
        visible: root.elevation > 0
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: root.elevation === 1 ? Qt.rgba(0, 0, 0, 0.10)
                   : root.elevation === 2 ? Qt.rgba(0, 0, 0, 0.18)
                   : Qt.rgba(0, 0, 0, 0.35)
        shadowBlur: root.elevation === 1 ? 0.35 : (root.elevation === 2 ? 0.65 : 0.85)
        shadowVerticalOffset: root.elevation === 1 ? 2 : (root.elevation === 2 ? 8 : 12)
    }

    Rectangle {
        anchors.fill: parent
        visible: root.elevation > 0
        radius: root.cornerRadius
        color: root.surfaceColor
        border.width: root.showBorder ? Clarity.hairline(Screen.devicePixelRatio) : 0
        border.color: Clarity.separator
    }

    Item {
        id: body
        anchors.fill: parent
    }
}
