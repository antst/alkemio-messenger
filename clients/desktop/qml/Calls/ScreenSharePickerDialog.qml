import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// 2-Step Capability-Flagged Screen Share Picker Dialog (ADR-0013 / Slice 6 / WP-UI6):
// - Driven by `CppScreenShareCapabilities` (`canEnumerateDisplays`, `canEnumerateWindows`,
//   `canCaptureSystemAudio`, `canToggleCursor`, `usesSystemPickerPortal`).
// - On X11/Windows: Screens | Windows tabs, 16:10 preview cards, double-click shares immediately.
// - On Linux Wayland (`usesSystemPickerPortal`): single XDG Desktop Portal trigger with options.
ClarityDialog {
    id: root

    property var appController: null
    property string activeTab: "screen" // "screen" | "window"
    property string selectedSourceId: ""
    property string selectedSourceTitle: ""
    property bool includeAudio: false
    property bool showCursor: true
    property string optimization: "text" // "text" | "motion"

    readonly property var caps: (appController && appController.screenShareCapabilities) ? appController.screenShareCapabilities : ({})
    readonly property bool usesPortal: Boolean(caps && caps.usesSystemPickerPortal)
    readonly property var allSources: (appController && appController.screenShareSources) ? appController.screenShareSources : []
    readonly property string shareError: (appController && appController.screenShareError) ? appController.screenShareError : ""

    readonly property var visibleSources: {
        const out = []
        for (let i = 0; i < allSources.length; ++i) {
            if (allSources[i].kind === activeTab) out.push(allSources[i])
        }
        return out
    }

    width: 560
    title: ClarityStrings.callsShareScreen

    function openPicker() {
        activeTab = "screen"
        if (appController) {
            appController.refreshScreenShareSources()
        }
        if (allSources.length > 0) {
            selectedSourceId = allSources[0].id
            selectedSourceTitle = allSources[0].title
        }
        open()
    }

    function commitShare() {
        if (!appController) return
        if (usesPortal) {
            appController.requestSystemPortalScreenShare(includeAudio, showCursor, optimization)
            close()
            return
        }
        const sid = selectedSourceId
        const title = selectedSourceTitle || "Screen"
        appController.startScreenShare(sid, title, includeAudio, showCursor, optimization)
        close()
    }

    ColumnLayout {
        width: parent.width
        spacing: ClarityTokens.space_s12

        // Clarity permission error card with Try Again action
        Rectangle {
            visible: root.shareError.length > 0
            Layout.fillWidth: true
            implicitHeight: errRow.implicitHeight + ClarityTokens.space_s16
            radius: ClarityTokens.radius_r10
            color: Qt.rgba(ClarityTokens.danger.r, ClarityTokens.danger.g, ClarityTokens.danger.b, 0.12)
            border.width: Clarity.hairline(Screen.devicePixelRatio)
            border.color: ClarityTokens.danger

            RowLayout {
                id: errRow
                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.statusAlert
                    size: 16
                    color: ClarityTokens.danger
                }

                Text {
                    Layout.fillWidth: true
                    text: root.shareError.length > 0 ? root.shareError : ClarityStrings.callsScreenPermission
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    wrapMode: Text.Wrap
                }

                ClarityButton {
                    variant: "secondary"
                    implicitHeight: 28
                    text: ClarityStrings.actionTryAgain
                    onClicked: if (root.appController) root.appController.setScreenShareError("")
                }
            }
        }

        // Wayland XDG Desktop Portal single-trigger view
        Rectangle {
            visible: root.usesPortal
            Layout.fillWidth: true
            implicitHeight: portalCol.implicitHeight + ClarityTokens.space_s24
            radius: ClarityTokens.radius_r10
            color: ClarityTokens.surfaceRaised
            border.width: Clarity.hairline(Screen.devicePixelRatio)
            border.color: ClarityTokens.separator

            ColumnLayout {
                id: portalCol
                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    Layout.alignment: Qt.AlignHCenter
                    iconUrl: ClarityIcons.callScreenShare
                    size: 28
                    color: ClarityTokens.accent
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: "Your desktop will ask you to pick a screen or window to share."
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    wrapMode: Text.Wrap
                }
            }
        }

        // X11 / Windows Screens | Windows tabs + 16:10 preview cards
        ColumnLayout {
            visible: !root.usesPortal
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s12

            RowLayout {
                spacing: ClarityTokens.space_s8

                ClarityPill {
                    visible: Boolean(root.caps.canEnumerateDisplays)
                    text: ClarityStrings.callsScreenTabsScreens
                    selected: root.activeTab === "screen"
                    onClicked: root.activeTab = "screen"
                }

                ClarityPill {
                    visible: Boolean(root.caps.canEnumerateWindows)
                    text: ClarityStrings.callsScreenTabsWindows
                    selected: root.activeTab === "window"
                    onClicked: root.activeTab = "window"
                }
            }

            Grid {
                Layout.fillWidth: true
                columns: 2
                columnSpacing: ClarityTokens.space_s12
                rowSpacing: ClarityTokens.space_s12

                readonly property real cardW: Math.floor((width - columnSpacing) / 2)

                Repeater {
                    model: root.visibleSources

                    Rectangle {
                        required property var modelData
                        readonly property bool isSel: root.selectedSourceId === modelData.id

                        width: parent.cardW
                        height: Math.round(parent.cardW * 10.0 / 16.0) + 40
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: isSel ? 2 : Clarity.hairline(Screen.devicePixelRatio)
                        border.color: isSel ? ClarityTokens.accent : ClarityTokens.separator

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: ClarityTokens.radius_r6
                                color: "#151920"
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: Qt.rgba(1, 1, 1, 0.08)

                                Column {
                                    anchors.centerIn: parent
                                    spacing: ClarityTokens.space_s4

                                    ClarityIcon {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        iconUrl: ClarityIcons.callScreenShare
                                        size: 24
                                        color: isSel ? "#2EC4DA" : "#A3ACB5"
                                    }

                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: modelData.subtitle || ""
                                        color: "#A3ACB5"
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: modelData.title
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedSourceId = modelData.id
                                root.selectedSourceTitle = modelData.title
                            }
                            onDoubleClicked: {
                                root.selectedSourceId = modelData.id
                                root.selectedSourceTitle = modelData.title
                                root.commitShare()
                            }
                        }
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: Clarity.hairline(Screen.devicePixelRatio)
            color: ClarityTokens.separator
        }

        // Screen share options (Share sound, Show pointer, Optimise for: Text / Motion)
        Flow {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s12

            ClarityPill {
                visible: Boolean(root.caps.canCaptureSystemAudio)
                text: ClarityStrings.callsScreenShareSound
                selected: root.includeAudio
                onClicked: root.includeAudio = !root.includeAudio
            }

            ClarityPill {
                visible: Boolean(root.caps.canToggleCursor)
                text: ClarityStrings.callsScreenShowPointer
                selected: root.showCursor
                onClicked: root.showCursor = !root.showCursor
            }

            Row {
                spacing: ClarityTokens.space_s4

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: ClarityStrings.callsScreenOptimizeFor + ":"
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }

                ClarityPill {
                    text: ClarityStrings.callsScreenOptimizeText
                    selected: root.optimization === "text"
                    onClicked: root.optimization = "text"
                }

                ClarityPill {
                    text: ClarityStrings.callsScreenOptimizeMotion
                    selected: root.optimization === "motion"
                    onClicked: root.optimization = "motion"
                }
            }
        }

        // Footer row: selected source label + Cancel + Share screen
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: ClarityTokens.space_s4

            Text {
                Layout.fillWidth: true
                text: root.selectedSourceTitle.length > 0
                      ? ClarityStrings.format(ClarityStrings.callsSharingStatus, { title: root.selectedSourceTitle })
                      : ""
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_secondary
                elide: Text.ElideRight
            }

            ClarityButton {
                variant: "ghost"
                implicitHeight: 34
                text: ClarityStrings.signinCancel
                onClicked: root.close()
            }

            ClarityButton {
                objectName: "screenShareConfirmBtn"
                variant: "primary"
                implicitHeight: 34
                iconSource: ClarityIcons.callScreenShare
                text: ClarityStrings.callsShareScreen
                onClicked: root.commitShare()
            }
        }
    }
}
