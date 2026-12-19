import QtQuick
import QtQuick.Controls

// In-window modal dialog layer (Clarity §7.3 & §8.1: scrim + centered radius-20 card).
Popup {
    id: root

    property string title: ""
    default property alias bodyData: dialogContent.data

    parent: Overlay.overlay
    anchors.centerIn: Overlay.overlay
    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    padding: Clarity.s20

    Overlay.modal: Rectangle {
        color: Qt.rgba(0, 0, 0, Clarity.darkMode ? 0.56 : 0.36)
    }

    background: ClarityCard {
        surfaceColor: Clarity.surfaceOverlay
        cornerRadius: Clarity.r20
        elevation: 2
    }

    contentItem: Column {
        spacing: Clarity.s16

        Row {
            visible: root.title.length > 0
            width: parent.width
            spacing: Clarity.s8

            Text {
                width: parent.width - closeBtn.width - Clarity.s8
                anchors.verticalCenter: parent.verticalCenter
                text: root.title
                color: Clarity.textPrimary
                font.pixelSize: Clarity.fontTitleSize
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }

            ClarityButton {
                id: closeBtn
                variant: "icon"
                iconName: "x"
                accessibleLabel: Strings.inspectorClose
                onClicked: root.close()
            }
        }

        Item {
            id: dialogContent
            width: parent.width
            implicitHeight: childrenRect.height
        }
    }
}
