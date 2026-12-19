import QtQuick 6.8
import QtQuick.Controls
import Alkemio.Clarity

// Timeline-level non-colliding Hover Toolbar backed 100% by ClarityTokens/Strings/Icons.
Item {
    id: root

    property string targetMessageId: ""
    property real anchorRowY: 0
    property var quickEmojis: ["\uD83D\uDC4D", "\u2764\uFE0F", "\uD83D\uDE02"]
    property bool active: false

    signal reactionPicked(string messageId, string emoji)
    signal addReactionRequested(string messageId, Item anchorItem)
    signal replyRequested(string messageId)
    signal threadRequested(string messageId)
    signal moreRequested(string messageId, Item anchorItem)

    function computeToolbarPosition(rowY, containerWidth, toolbarWidth, toolbarHeight) {
        const xPos = Math.max(8, containerWidth - toolbarWidth - ClarityTokens.layout_rowGutter)
        const rawY = rowY - toolbarHeight / 2
        const yPos = Math.max(ClarityTokens.space_s4, rawY)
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
    implicitWidth: barRow.implicitWidth + ClarityTokens.space_s8
    implicitHeight: ClarityTokens.layout_hoverToolbarHeight + 2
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
        interval: ClarityTokens.motion_hoverToolbarShowMs
        repeat: false
        onTriggered: {
            root.targetMessageId = root.pendingMessageId
            root.anchorRowY = root.pendingRowY
            root.active = true
        }
    }

    Timer {
        id: hideTimer
        interval: ClarityTokens.motion_hoverToolbarExitGraceMs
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
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 1

        Row {
            id: barRow
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s2

            Repeater {
                model: root.quickEmojis

                ClarityButton {
                    required property string modelData
                    variant: "icon"
                    isEmoji: true
                    implicitWidth: 28
                    implicitHeight: 28
                    cornerRadius: ClarityTokens.radius_r6
                    text: modelData
                    accessibleLabel: ClarityStrings.timelineReactionsAdd + " " + modelData
                    onClicked: root.reactionPicked(root.targetMessageId, modelData)
                }
            }

            ClarityButton {
                id: addReactBtn
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: ClarityTokens.radius_r6
                iconSource: ClarityIcons.messageReact
                accessibleLabel: ClarityStrings.timelineReactionsAdd
                onClicked: root.addReactionRequested(root.targetMessageId, addReactBtn)
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: ClarityTokens.radius_r6
                iconSource: ClarityIcons.messageReply
                accessibleLabel: ClarityStrings.timelineReply
                onClicked: root.replyRequested(root.targetMessageId)
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: ClarityTokens.radius_r6
                iconSource: ClarityIcons.messageThread
                accessibleLabel: ClarityStrings.inspectorThread
                onClicked: root.threadRequested(root.targetMessageId)
            }

            ClarityButton {
                id: moreBtn
                variant: "icon"
                implicitWidth: 28
                implicitHeight: 28
                cornerRadius: ClarityTokens.radius_r6
                iconSource: ClarityIcons.actionMore
                accessibleLabel: ClarityStrings.timelineMoreActions
                onClicked: root.moreRequested(root.targetMessageId, moreBtn)
            }
        }
    }
}
