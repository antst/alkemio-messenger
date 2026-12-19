import QtQuick
import QtQuick.Controls
import Alkemio.Clarity

// Timeline-level non-colliding Hover Toolbar (Clarity §3.5 & WP-UI2):
// Hosted above the ListView (never clipped by delegates), trailing inset 16 px,
// vertically centered on hovered row's top edge (clamped inside top edge for first visible row),
// with 80 ms show delay and 120 ms exit grace while crossing onto the toolbar.
Item {
    id: root

    property string targetMessageId: ""
    property real anchorRowY: 0
    property var quickEmojis: ["👍", "❤️", "😂"]
    property bool active: false

    signal reactionPicked(string messageId, string emoji)
    signal addReactionRequested(string messageId, Item anchorItem)
    signal replyRequested(string messageId)
    signal threadRequested(string messageId)
    signal moreRequested(string messageId, Item anchorItem)

    function computeToolbarPosition(rowY, containerWidth, toolbarWidth, toolbarHeight) {
        const xPos = Math.max(8, containerWidth - toolbarWidth - Clarity.rowGutter)
        // Center on row top edge; flip inside the row when hovering near top of timeline.
        const rawY = rowY - toolbarHeight / 2
        const yPos = Math.max(Clarity.s4, rawY)
        return Qt.point(xPos, yPos)
    }

    function requestShow(messageId, rowY) {
        hideTimer.stop()
        pendingMessageId = messageId
        pendingRowY = rowY
        if (active) {
            targetMessageId = messageId
            anchorRowY = rowY
        } else {
            showTimer.restart()
        }
    }

    function requestHide() {
        showTimer.stop()
        if (!toolbarHover.hovered) {
            hideTimer.restart()
        }
    }

    function hideImmediately() {
        showTimer.stop()
        hideTimer.stop()
        active = false
        targetMessageId = ""
    }

    property string pendingMessageId: ""
    property real pendingRowY: 0

    readonly property point pos: computeToolbarPosition(
        anchorRowY,
        parent ? parent.width : 800,
        implicitWidth,
        implicitHeight
    )

    x: pos.x
    y: pos.y
    z: 50
    implicitWidth: barRow.implicitWidth + Clarity.s8
    implicitHeight: 34
    width: implicitWidth
    height: implicitHeight
    visible: active && targetMessageId.length > 0
    opacity: visible ? 1.0 : 0.0

    Behavior on opacity {
        enabled: Clarity.fastMs > 0
        NumberAnimation { duration: Clarity.fastMs }
    }

    Timer {
        id: showTimer
        interval: 80
        repeat: false
        onTriggered: {
            root.targetMessageId = root.pendingMessageId
            root.anchorRowY = root.pendingRowY
            root.active = true
        }
    }

    Timer {
        id: hideTimer
        interval: 120
        repeat: false
        onTriggered: {
            if (!toolbarHover.hovered) {
                root.active = false
            }
        }
    }

    HoverHandler {
        id: toolbarHover
        onHoveredChanged: {
            if (hovered) {
                hideTimer.stop()
            } else {
                hideTimer.restart()
            }
        }
    }

    ClarityCard {
        anchors.fill: parent
        surfaceColor: Clarity.surfaceOverlay
        cornerRadius: Clarity.r14
        elevation: 1

        Row {
            id: barRow
            anchors.centerIn: parent
            spacing: Clarity.s2

            Repeater {
                model: root.quickEmojis

                ClarityButton {
                    required property string modelData
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    cornerRadius: Clarity.r6
                    text: modelData
                    accessibleLabel: "React with " + modelData
                    onClicked: root.reactionPicked(root.targetMessageId, modelData)
                }
            }

            ClarityButton {
                id: addReactBtn
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: Clarity.r6
                iconName: "smile"
                accessibleLabel: "Add reaction"
                onClicked: root.addReactionRequested(root.targetMessageId, addReactBtn)
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: Clarity.r6
                iconName: "reply"
                accessibleLabel: "Reply"
                onClicked: root.replyRequested(root.targetMessageId)
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: Clarity.r6
                iconName: "message-square"
                accessibleLabel: "Reply in thread"
                onClicked: root.threadRequested(root.targetMessageId)
            }

            ClarityButton {
                id: moreBtn
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: Clarity.r6
                iconName: "more-horizontal"
                accessibleLabel: "More actions"
                onClicked: root.moreRequested(root.targetMessageId, moreBtn)
            }
        }
    }
}
