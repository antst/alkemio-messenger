import QtQuick 6.8
import QtQuick.Layouts
import Alkemio.Clarity

// Compact Minimized Call Card pinned to the bottom of the chat sidebar (ADR-0013 / Slice 6).
// Shown ONLY when Rust `resolve_call_surface(hasActiveCall, stageExpanded) == MinimizedCard`.
Rectangle {
    id: root

    property var appController: null
    readonly property bool isMinimized: Boolean(appController && appController.callSurfaceMode === "minimized")
    readonly property bool micOn: Boolean(appController && appController.callMicEnabled)

    visible: isMinimized
    implicitHeight: isMinimized ? 68 : 0
    color: ClarityTokens.surfaceRaised
    radius: ClarityTokens.radius_r10
    border.width: Clarity.hairline(Screen.devicePixelRatio)
    border.color: ClarityTokens.separator

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: ClarityTokens.space_s12
        anchors.rightMargin: ClarityTokens.space_s8
        spacing: ClarityTokens.space_s8

        // Clickable info block to expand back to full stage
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 2

                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Rectangle {
                        width: 8
                        height: 8
                        radius: 4
                        color: ClarityTokens.success
                    }

                    Text {
                        Layout.fillWidth: true
                        text: (root.appController && root.appController.callRoomTitle) ? root.appController.callRoomTitle : ""
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                        elide: Text.ElideRight
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: (root.appController && root.appController.callElapsedText) ? root.appController.callElapsedText : "00:00"
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    font.family: "monospace"
                }
            }

            MouseArea {
                objectName: "minimizedCallExpandArea"
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                Accessible.role: Accessible.Button
                Accessible.name: ClarityStrings.callsExpandStage
                onClicked: if (root.appController) root.appController.expandCallStage()
            }
        }

        ClarityButton {
            objectName: "minimizedCallMuteBtn"
            variant: "icon"
            implicitWidth: 32
            implicitHeight: 32
            iconSource: root.micOn ? ClarityIcons.composerMic : ClarityIcons.composerMicOff
            destructive: !root.micOn
            accessibleLabel: root.micOn ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic
            onClicked: if (root.appController) root.appController.toggleCallMic()
        }

        ClarityButton {
            objectName: "minimizedCallExpandBtn"
            variant: "icon"
            implicitWidth: 32
            implicitHeight: 32
            iconSource: ClarityIcons.mediaMaximize
            accessibleLabel: ClarityStrings.callsExpandStage
            onClicked: if (root.appController) root.appController.expandCallStage()
        }

        ClarityButton {
            objectName: "minimizedCallLeaveBtn"
            variant: "danger"
            implicitWidth: 32
            implicitHeight: 32
            cornerRadius: 16
            iconSource: ClarityIcons.callPhoneOff
            accessibleLabel: ClarityStrings.callsLeave
            onClicked: if (root.appController) root.appController.leaveCall()
        }
    }
}
