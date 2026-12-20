import QtQuick 6.8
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
    padding: ClarityTokens.space_s20

    Overlay.modal: Rectangle {
        color: Qt.rgba(0, 0, 0, ClarityTokens.dark ? 0.56 : 0.36)
    }

    background: ClarityCard {
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r20
        elevation: 2
    }

    contentItem: Column {
        spacing: ClarityTokens.space_s16

        Row {
            visible: root.title.length > 0
            width: parent.width
            spacing: ClarityTokens.space_s8

            Text {
                width: parent.width - closeBtn.width - ClarityTokens.space_s8
                anchors.verticalCenter: parent.verticalCenter
                text: root.title
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_title
                font.weight: ClarityTokens.fontWeight_title
                elide: Text.ElideRight
            }

            ClarityButton {
                id: closeBtn
                variant: "icon"
                iconSource: ClarityIcons.actionClose
                accessibleLabel: ClarityStrings.inspectorClose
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
