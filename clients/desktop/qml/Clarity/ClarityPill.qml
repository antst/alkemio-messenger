import QtQuick 6.8
import QtQuick.Controls

// Quiet folder chip & wrapping reaction pill backed by `ClarityTokens`.
AbstractButton {
    id: root

    property bool selected: false
    property bool ownReaction: false
    property string emoji: ""
    property int badgeCount: 0
    property bool mutedBadge: false
    property string accessibleLabel: text

    implicitHeight: ClarityTokens.layout_reactionPillHeight
    implicitWidth: pillRow.implicitWidth + ClarityTokens.space_s12
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus

    Accessible.role: Accessible.Button
    Accessible.name: accessibleLabel.length > 0 ? accessibleLabel : (emoji + " " + badgeCount)

    background: Rectangle {
        radius: height / 2
        color: {
            if (root.selected || root.ownReaction) return ClarityTokens.surfaceSelected
            if (root.down) return ClarityTokens.surfacePressed
            if (root.hovered) return ClarityTokens.surfaceHover
            return root.emoji.length > 0 ? ClarityTokens.surfaceRaised : "transparent"
        }
        border.width: {
            if (root.activeFocus) return 2
            if (root.ownReaction || root.selected) return 1
            return root.emoji.length > 0 ? Clarity.hairline(Screen.devicePixelRatio) : 0
        }
        border.color: (root.activeFocus || root.ownReaction || root.selected)
                      ? ClarityTokens.accent : ClarityTokens.separator

        Behavior on color {
            enabled: Clarity.fastMs > 0
            ColorAnimation { duration: Clarity.fastMs }
        }
    }

    contentItem: Item {
        implicitWidth: pillRow.implicitWidth
        implicitHeight: pillRow.implicitHeight

        Row {
            id: pillRow
            anchors.centerIn: parent
            spacing: 5

            Text {
                visible: root.emoji.length > 0
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.emoji
                font.family: "Noto Color Emoji"
                font.pixelSize: 15
            }

            Text {
                visible: root.text.length > 0
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.text
                color: (root.selected || root.ownReaction)
                       ? (ClarityTokens.dark ? "#5CE1F5" : "#085968")
                       : ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: (root.selected || root.ownReaction) ? Font.DemiBold : Font.Medium
            }

            Text {
                visible: root.badgeCount > 0
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.badgeCount > 99 ? "99+" : String(root.badgeCount)
                color: root.mutedBadge
                       ? ClarityTokens.textSecondary
                       : ((root.selected || root.ownReaction)
                              ? (ClarityTokens.dark ? "#5CE1F5" : "#085968")
                              : ClarityTokens.accent)
                font.pixelSize: ClarityTokens.fontSize_badge
                font.weight: ClarityTokens.fontWeight_badge
            }
        }
    }
}
