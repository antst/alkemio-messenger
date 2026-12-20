import QtQuick 6.8
import QtQuick.Controls
import Alkemio.Clarity

// Timeline-level non-colliding Hover Toolbar backed 100% by ClarityTokens/Strings/Icons.
Item {
    id: root

    property string targetMessageId: ""
    property real anchorRowY: 0
    property real anchorRowHeight: 44
    property real contentTrailingX: 0
    property var quickEmojis: ["\uD83D\uDC4D", "\u2764\uFE0F", "\uD83D\uDE02"]
    property bool active: false
    readonly property bool pointerLocked: toolbarHover.hovered || corridorLockTimer.running

    signal reactionPicked(string messageId, string emoji)
    signal addReactionRequested(string messageId, Item anchorItem)
    signal replyRequested(string messageId)
    signal threadRequested(string messageId)
    signal moreRequested(string messageId, Item anchorItem)

    // Smart non-colliding HoverToolbar placement (ADR-0013 / Clarity §3.5):
    // 1. Whenever there is horizontal room to the RIGHT of the message content inside the row,
    //    place the toolbar cleanly beside the text (inside the row, zero text overlap, capped <= 760 px).
    // 2. When a long wrapped line extends under the pill's X range, lift cleanly above the row
    //    (rowTop - toolbarHeight / 2) with safe-corridor hover-lock so adjacent rows never steal focus.
    function computeToolbarPosition(rowY, rowHeight, containerWidth, toolbarWidth, toolbarHeight, trailingX) {
        const edgeRight = Math.max(8, containerWidth - toolbarWidth - ClarityTokens.layout_timelineHorizontalPadding)
        const rightOfText = (trailingX > 0 ? trailingX + 12 : 0)
        const fitsBesideText = (trailingX > 0) && (rightOfText <= edgeRight)

        if (fitsBesideText) {
            const xBeside = Math.max(rightOfText, Math.min(edgeRight, Math.min(760, Math.max(rightOfText, 560))))
            const innerY = (rowHeight > 0 && rowHeight < toolbarHeight + 8)
                           ? (rowY + Math.max(0, (rowHeight - toolbarHeight) / 2))
                           : (rowY + 4)
            return Qt.point(Math.min(edgeRight, xBeside), Math.max(ClarityTokens.space_s4, innerY))
        }

        const xAbove = Math.max(8, Math.min(edgeRight, 760))
        const yAbove = Math.max(ClarityTokens.space_s4, rowY - toolbarHeight / 2)
        return Qt.point(xAbove, yAbove)
    }

    function requestShow(messageId, rowY, rowHeight, trailingX) {
        // Hover-lock / safe-corridor: while pointer is inside HoverToolbar or crossing corridor,
        // do not let adjacent message delegates steal focus.
        if (pointerLocked && active && targetMessageId.length > 0 && targetMessageId !== messageId) {
            return
        }
        hideTimer.stop()
        pendingMessageId = messageId
        pendingRowY = rowY
        pendingRowHeight = rowHeight || 44
        pendingTrailingX = trailingX || 0
        if (active) {
            targetMessageId = messageId
            anchorRowY = pendingRowY
            anchorRowHeight = pendingRowHeight
            contentTrailingX = pendingTrailingX
        } else {
            showTimer.restart()
        }
    }

    // Accepts messageId so Qt 6's enter-before-leave ordering across adjacent rows
    // NEVER hides the newly hovered row's toolbar.
    function requestHide(messageId) {
        if (messageId && messageId.length > 0 &&
            messageId !== targetMessageId && messageId !== pendingMessageId) {
            return
        }
        showTimer.stop()
        if (!toolbarHover.hovered) {
            corridorLockTimer.restart()
            hideTimer.restart()
        }
    }

    function hideImmediately() {
        showTimer.stop()
        hideTimer.stop()
        corridorLockTimer.stop()
        active = false
        targetMessageId = ""
    }

    property string pendingMessageId: ""
    property real pendingRowY: 0
    property real pendingRowHeight: 44
    property real pendingTrailingX: 0

    readonly property point pos: computeToolbarPosition(
        anchorRowY,
        anchorRowHeight,
        parent ? parent.width : 800,
        implicitWidth,
        implicitHeight,
        contentTrailingX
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
            root.anchorRowHeight = root.pendingRowHeight
            root.contentTrailingX = root.pendingTrailingX
            root.active = true
        }
    }

    Timer {
        id: corridorLockTimer
        interval: ClarityTokens.motion_hoverToolbarExitGraceMs
        repeat: false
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
