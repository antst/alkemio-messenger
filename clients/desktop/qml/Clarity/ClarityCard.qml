import QtQuick 6.8
import QtQuick.Effects

// Clarity surface container with 1-device-pixel hairline border and `ClarityTokens` elevation (0|1|2|3).
Item {
    id: root

    property color surfaceColor: ClarityTokens.surfaceRaised
    property int cornerRadius: ClarityTokens.radius_r10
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
        border.color: ClarityTokens.separator
    }

    MultiEffect {
        anchors.fill: shadowSource
        source: shadowSource
        visible: root.elevation > 0
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: root.elevation === 1 ? ClarityTokens.shadowColor_e1
                   : root.elevation === 2 ? ClarityTokens.shadowColor_e2
                   : ClarityTokens.shadowColor_e3
        shadowBlur: root.elevation === 1 ? 0.35 : (root.elevation === 2 ? 0.65 : 0.85)
        shadowVerticalOffset: root.elevation === 1 ? ClarityTokens.shadowOffsetY_e1
                            : (root.elevation === 2 ? ClarityTokens.shadowOffsetY_e2 : ClarityTokens.shadowOffsetY_e3)
    }

    Rectangle {
        anchors.fill: parent
        visible: root.elevation > 0
        radius: root.cornerRadius
        color: root.surfaceColor
        border.width: root.showBorder ? Clarity.hairline(Screen.devicePixelRatio) : 0
        border.color: ClarityTokens.separator
    }

    Item {
        id: body
        anchors.fill: parent
    }
}
