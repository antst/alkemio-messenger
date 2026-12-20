import QtQuick 6.8
import QtQuick.Layouts
import Alkemio.Clarity

// Floating top-right Incoming Call Card (ADR-0013 / Slice 6 / WP-UI6).
// Action order: Accept | Video | Decline (matching Clarity spec & macOS).
Item {
    id: root

    property var appController: null
    readonly property var info: (appController && appController.incomingCall) ? appController.incomingCall : ({})
    readonly property bool isIncoming: Boolean(appController && appController.hasIncomingCall)
    readonly property string callerName: (info && info.callerName) ? info.callerName : ""
    readonly property string roomTitle: (info && info.roomTitle) ? info.roomTitle : ""
    readonly property bool showSubtitle: roomTitle.length > 0 && roomTitle !== callerName

    visible: isIncoming
    width: 332
    implicitHeight: cardCol.implicitHeight + ClarityTokens.space_s24
    height: implicitHeight
    z: 210

    // Crisp multi-layer ambient drop shadow (visible on Light & Dark canvases on all GPUs + llvmpipe)
    Rectangle {
        anchors.fill: cardSurface
        anchors.topMargin: 4
        anchors.leftMargin: -1
        anchors.rightMargin: -1
        anchors.bottomMargin: -5
        radius: ClarityTokens.radius_r14 + 1
        color: ClarityTokens.dark ? Qt.rgba(0, 0, 0, 0.36) : Qt.rgba(0, 0, 0, 0.08)
    }

    Rectangle {
        anchors.fill: cardSurface
        anchors.topMargin: 2
        anchors.bottomMargin: -2
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.dark ? Qt.rgba(0, 0, 0, 0.24) : Qt.rgba(0, 0, 0, 0.06)
    }

    ClarityCard {
        id: cardSurface
        anchors.fill: parent
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 2

        ColumnLayout {
            id: cardCol
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s12
            spacing: ClarityTokens.space_s12

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s12

                ClarityAvatar {
                    size: ClarityTokens.avatar_list
                    mxcUri: (root.info && root.info.callerAvatarMxc) ? root.info.callerAvatarMxc : ""
                    monogram: (root.info && root.info.callerMonogram) ? root.info.callerMonogram : "?"
                    colorIndex: (root.info && root.info.callerColorIndex !== undefined) ? root.info.callerColorIndex : 1
                    online: true
                    ringColor: ClarityTokens.surfaceOverlay
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Text {
                        Layout.fillWidth: true
                        text: ClarityStrings.format(ClarityStrings.callsIncoming, { name: root.callerName })
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: root.showSubtitle
                        Layout.fillWidth: true
                        text: root.roomTitle
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                    }
                }
            }

            // Action order: Accept | Video | Decline
            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    objectName: "incomingCallAcceptBtn"
                    Layout.fillWidth: true
                    variant: "primary"
                    implicitHeight: 34
                    iconSource: ClarityIcons.callPhone
                    text: ClarityStrings.callsAccept
                    onClicked: if (root.appController) root.appController.acceptIncomingCall(false)
                }

                ClarityButton {
                    objectName: "incomingCallVideoBtn"
                    variant: "secondary"
                    implicitHeight: 34
                    iconSource: ClarityIcons.callVideo
                    text: ClarityStrings.callsAcceptVideo
                    onClicked: if (root.appController) root.appController.acceptIncomingCall(true)
                }

                ClarityButton {
                    objectName: "incomingCallDeclineBtn"
                    Layout.fillWidth: true
                    variant: "ghost"
                    destructive: true
                    implicitHeight: 34
                    iconSource: ClarityIcons.callPhoneOff
                    text: ClarityStrings.callsDecline
                    onClicked: if (root.appController) root.appController.declineIncomingCall()
                }
            }
        }
    }
}
