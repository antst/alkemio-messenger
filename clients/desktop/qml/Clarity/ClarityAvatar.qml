import QtQuick 6.8
import QtQuick.Effects

// Deterministic Alkemio avatar backed by `ClarityTokens` (photo or monogram + online presence ring).
Item {
    id: root

    property string mxcUri: ""
    property string monogram: "?"
    property int colorIndex: 0
    property int size: ClarityTokens.avatar_list
    property bool online: false
    property color ringColor: ClarityTokens.surfaceSidebar

    implicitWidth: size
    implicitHeight: size

    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: Clarity.avatarColor(root.colorIndex)

        Text {
            anchors.centerIn: parent
            visible: avatarImage.status !== Image.Ready
            text: root.monogram.length > 0 ? root.monogram : "?"
            color: "#FFFFFF"
            font.pixelSize: Math.max(10, Math.round(root.size * 0.38))
            font.weight: Font.DemiBold
        }
    }

    Image {
        id: avatarImage
        anchors.fill: parent
        visible: false
        layer.enabled: status === Image.Ready
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        source: root.mxcUri.length > 0
                ? ("image://alkemio-media/" + encodeURIComponent(root.mxcUri))
                : ""
        sourceSize.width: Math.round(root.size * Screen.devicePixelRatio)
        sourceSize.height: Math.round(root.size * Screen.devicePixelRatio)
    }

    Rectangle {
        id: maskShape
        anchors.fill: parent
        radius: width / 2
        color: "#FFFFFF"
        visible: false
        layer.enabled: avatarImage.status === Image.Ready
    }

    MultiEffect {
        anchors.fill: parent
        source: avatarImage
        maskEnabled: true
        maskSource: maskShape
        visible: avatarImage.status === Image.Ready
    }

    Rectangle {
        visible: root.online
        width: Math.max(8, Math.round(root.size * 0.27))
        height: width
        radius: width / 2
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        color: ClarityTokens.success
        border.width: 2
        border.color: root.ringColor
    }
}
