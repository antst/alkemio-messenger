import QtQuick 6.8
import QtQuick.Layouts
import Alkemio.Clarity

// Compact Minimized Call Card pinned to the bottom of the chat sidebar (ADR-0013 / Slice 6).
// Shown ONLY when Rust `resolve_call_surface(hasActiveCall, stageExpanded) == MinimizedCard`.
Rectangle {
    id: root

    property var appController: null
    readonly property bool isMinimized: Boolean(appController && appController.callSurfaceMode === "minimized")
    readonly property bool isUndocked: Boolean(appController && appController.activeCallUndocked)
    readonly property bool micOn: Boolean(appController && appController.callMicEnabled)

    visible: isMinimized
    implicitHeight: isMinimized ? (isUndocked ? 86 : 68) : 0
    color: ClarityTokens.surfaceRaised
    radius: ClarityTokens.radius_r10
    border.width: Clarity.hairline(Screen.devicePixelRatio)
    border.color: ClarityTokens.separator

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: ClarityTokens.space_s12
        anchors.rightMargin: ClarityTokens.space_s8
        anchors.topMargin: ClarityTokens.space_s8
        anchors.bottomMargin: ClarityTokens.space_s8
        spacing: ClarityTokens.space_s4

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: ClarityTokens.space_s8

            // Clickable info block to expand (docked) or focus (undocked)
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
                        objectName: "minimizedCallSubtitle"
                        Layout.fillWidth: true
                        text: {
                            const elapsed = (root.appController && root.appController.callElapsedText)
                                            ? root.appController.callElapsedText : "00:00"
                            return root.isUndocked
                                   ? (ClarityStrings.callsInSeparateWindow + " · " + elapsed)
                                   : elapsed
                        }
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.family: root.isUndocked ? "" : "monospace"
                        elide: Text.ElideRight
                    }
                }

                MouseArea {
                    objectName: "minimizedCallExpandArea"
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: root.isUndocked ? ClarityStrings.callsFocusWindow : ClarityStrings.callsExpandStage
                    onClicked: {
                        if (!root.appController) return
                        if (root.isUndocked) root.appController.focusCallWindow()
                        else root.appController.expandCallStage()
                    }
                }
            }

            ClarityButton {
                objectName: "minimizedCallMuteBtn"
                variant: "icon"
                implicitWidth: 30
                implicitHeight: 30
                iconSource: root.micOn ? ClarityIcons.composerMic : ClarityIcons.composerMicOff
                destructive: !root.micOn
                accessibleLabel: root.micOn ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic
                onClicked: if (root.appController) root.appController.toggleCallMic()
            }

            ClarityButton {
                objectName: "minimizedCallExpandBtn"
                visible: !root.isUndocked
                variant: "icon"
                implicitWidth: 30
                implicitHeight: 30
                iconSource: ClarityIcons.mediaMaximize
                accessibleLabel: ClarityStrings.callsExpandStage
                onClicked: if (root.appController) root.appController.expandCallStage()
            }

            ClarityButton {
                objectName: "minimizedCallLeaveBtn"
                variant: "danger"
                implicitWidth: 30
                implicitHeight: 30
                cornerRadius: 15
                iconSource: ClarityIcons.callPhoneOff
                accessibleLabel: ClarityStrings.callsLeave
                onClicked: if (root.appController) root.appController.leaveCall()
            }
        }

        // Undocked action row: primary "Show call" + secondary "Dock"
        RowLayout {
            visible: root.isUndocked
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s8

            ClarityButton {
                objectName: "minimizedCallFocusBtn"
                Layout.fillWidth: true
                variant: "primary"
                implicitHeight: 26
                text: ClarityStrings.callsFocusWindow
                onClicked: if (root.appController) root.appController.focusCallWindow()
            }

            ClarityButton {
                objectName: "minimizedCallDockBtn"
                variant: "secondary"
                implicitHeight: 26
                iconSource: ClarityIcons.callDock
                text: ClarityStrings.callsDock
                onClicked: if (root.appController) root.appController.dockCallWindow()
            }
        }
    }
}
