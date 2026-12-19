import QtQuick
import QtQuick.Controls

// Quiet folder chip & wrapping reaction pill (Clarity §3.6 & §6.2).
AbstractButton {
    id: root

    property bool selected: false
    property bool ownReaction: false
    property string emoji: ""
    property int badgeCount: 0
    property bool mutedBadge: false
    property string accessibleLabel: text

    implicitHeight: 26
    implicitWidth: pillRow.implicitWidth + Clarity.s16
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus

    Accessible.role: Accessible.Button
    Accessible.name: accessibleLabel.length > 0 ? accessibleLabel : (emoji + " " + badgeCount)

    background: Rectangle {
        radius: height / 2
        color: {
            if (root.selected || root.ownReaction) return Clarity.surfaceSelected
            if (root.down) return Clarity.surfacePressed
            if (root.hovered) return Clarity.surfaceHover
            return root.emoji.length > 0 ? Clarity.surfaceRaised : "transparent"
        }
        border.width: root.activeFocus ? 2 : (root.ownReaction ? 1 : 0)
        border.color: Clarity.accent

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
                text: root.emoji
                font.pixelSize: 15
            }

            Text {
                visible: root.text.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.text
                color: (root.selected || root.ownReaction) ? Clarity.accent : Clarity.textSecondary
                font.pixelSize: Clarity.fontSecondarySize
                font.weight: (root.selected || root.ownReaction) ? Font.DemiBold : Font.Medium
            }

            Text {
                visible: root.badgeCount > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.badgeCount > 99 ? "99+" : String(root.badgeCount)
                color: root.mutedBadge ? Clarity.textTertiary : Clarity.accent
                font.pixelSize: Clarity.fontBadgeSize
                font.weight: Font.DemiBold
            }
        }
    }
}
