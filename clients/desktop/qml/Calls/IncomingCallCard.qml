import QtQuick 6.8
import QtQuick.Layouts
import Alkemio.Clarity

// Floating top-right Incoming Call Card (ADR-0013 / Slice 6 / WP-UI6).
ClarityCard {
    id: root

    property var appController: null
    readonly property var info: (appController && appController.incomingCall) ? appController.incomingCall : ({})
    readonly property bool isIncoming: Boolean(appController && appController.hasIncomingCall)

    visible: isIncoming
    width: 332
    implicitHeight: cardCol.implicitHeight + ClarityTokens.space_s24
    height: implicitHeight
    surfaceColor: ClarityTokens.surfaceOverlay
    cornerRadius: ClarityTokens.radius_r14
    elevation: 2
    z: 210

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
                    text: ClarityStrings.format(ClarityStrings.callsIncoming, {
                        name: (root.info && root.info.callerName) ? root.info.callerName : ""
                    })
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    elide: Text.ElideRight
                }

                Text {
                    visible: text.length > 0
                    Layout.fillWidth: true
                    text: (root.info && root.info.roomTitle) ? root.info.roomTitle : ""
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    elide: Text.ElideRight
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s8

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
        }
    }
}
