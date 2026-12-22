import QtQuick 6.8

// Deterministic Alkemio avatar backed by `ClarityTokens` (photo or monogram + online presence ring).
// Uses an anti-aliased Canvas circular mask so photos render sharply on both GPU and software (`llvmpipe`).
Item {
    id: root

    property string mxcUri: ""
    property string monogram: "?"
    property int colorIndex: 0
    property int size: ClarityTokens.avatar_list
    property bool online: false
    // Live presence state: "online" | "unavailable" | "offline" | "" (hidden).
    // Backward-compatible with legacy `online: true` callers when `presence` is unset.
    property string presence: ""
    property color ringColor: ClarityTokens.surfaceSidebar

    readonly property string effectivePresence: {
        if (presence.length > 0) return presence
        return online ? "online" : ""
    }

    // Security invariant: ONLY accept authenticated `mxc://` media URIs routed through
    // `image://alkemio-media/`. Reject http/https/file/qrc/image schemes so untrusted room or
    // member avatars can never bypass media auth or leak client IP / read timing.
    readonly property string resolvedSource: {
        if (!mxcUri || !mxcUri.startsWith("mxc://")) return ""
        return "image://alkemio-media/" + encodeURIComponent(mxcUri)
    }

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
        visible: status === Image.Ready
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        smooth: true
        source: root.resolvedSource
        sourceSize.width: Math.max(32, Math.round(root.size * Screen.devicePixelRatio))
        sourceSize.height: Math.max(32, Math.round(root.size * Screen.devicePixelRatio))
    }

    // Anti-aliased circular corner mask (outer CW rect + inner CCW circle filled with ringColor)
    Canvas {
        id: circleMask
        anchors.fill: parent
        visible: avatarImage.status === Image.Ready
        antialiasing: true
        renderStrategy: Canvas.Cooperative

        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Connections {
            target: root
            function onRingColorChanged() { circleMask.requestPaint() }
        }
        Connections {
            target: ClarityTokens
            function onDarkChanged() { circleMask.requestPaint() }
        }

        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            const w = width
            const h = height
            const r = Math.min(w, h) / 2
            ctx.fillStyle = root.ringColor
            ctx.beginPath()
            ctx.moveTo(0, 0)
            ctx.lineTo(w, 0)
            ctx.lineTo(w, h)
            ctx.lineTo(0, h)
            ctx.closePath()
            ctx.arc(w / 2, h / 2, Math.max(0, r - 0.3), 0, Math.PI * 2, true)
            ctx.closePath()
            ctx.fill("evenodd")
        }
    }

    Rectangle {
        objectName: "clarityAvatarPresenceDot"
        visible: root.effectivePresence.length > 0
        Accessible.role: Accessible.Indicator
        Accessible.name: {
            if (root.effectivePresence === "online") return "Online"
            if (root.effectivePresence === "unavailable") return "Away"
            if (root.effectivePresence === "offline") return "Offline"
            return ""
        }
        width: Math.max(8, Math.round(root.size * 0.27))
        height: width
        radius: width / 2
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        color: {
            if (root.effectivePresence === "online") return ClarityTokens.success
            if (root.effectivePresence === "unavailable") return ClarityTokens.warning
            if (root.effectivePresence === "offline") {
                return Qt.rgba(ClarityTokens.textTertiary.r,
                               ClarityTokens.textTertiary.g,
                               ClarityTokens.textTertiary.b,
                               0.55)
            }
            return "transparent"
        }
        border.width: 2
        border.color: root.ringColor
    }
}
