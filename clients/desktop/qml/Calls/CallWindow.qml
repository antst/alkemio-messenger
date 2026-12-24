import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity

// Undocked Pop-Out Call Window (v0.0.4):
// - Independent top-level OS Window hosting the SAME live CallVideoHub + AlkemioController session (zero reconnect).
// - Col 1: CallStage (isUndocked: true), Col 2: toggleable InCallChatPane bound strictly to `callTimeline`.
// - Closing via OS titlebar X cleanly docks back into the main window WITHOUT hanging up!
Window {
    id: root

    objectName: "callWindow"
    property var appController: null
    property bool explicitQuitRequested: false

    readonly property bool isUndockedActive: Boolean(appController && appController.hasActiveCall && appController.activeCallUndocked)

    visible: isUndockedActive
    flags: Qt.Window
    modality: Qt.NonModal
    width: (appController && appController.callChatVisible) ? 1180 : 900
    height: 680
    minimumWidth: 640
    minimumHeight: 460
    color: ClarityTokens.surfaceStage
    title: (appController && appController.callRoomTitle)
           ? (appController.callRoomTitle + " — " + ClarityStrings.appName)
           : ClarityStrings.appName

    onClosing: (close) => {
        if (!explicitQuitRequested && root.appController &&
            root.appController.hasActiveCall && root.appController.activeCallUndocked) {
            close.accepted = false
            root.appController.dockCallWindow()
        }
    }

    Component.onCompleted: {
        if (appController && typeof appController.syncNativeWindowTheme === "function") {
            appController.syncNativeWindowTheme(root)
        }
    }

    Connections {
        target: root.appController
        ignoreUnknownSignals: true
        function onAppearanceChanged() {
            if (root.appController && typeof root.appController.syncNativeWindowTheme === "function") {
                root.appController.syncNativeWindowTheme(root)
            }
        }
    }

    SplitView {
        anchors.fill: parent
        orientation: Qt.Horizontal

        handle: Rectangle {
            implicitWidth: 1
            color: ClarityTokens.separator
        }

        // Col 1: Live Call Stage (same CallVideoHub, zero reconnect)
        CallStage {
            id: undockedStage
            objectName: "undockedCallStage"
            SplitView.fillWidth: true
            SplitView.minimumWidth: 460
            SplitView.fillHeight: true
            appController: root.appController
            isUndocked: true
            onOpenScreenSharePickerRequested: undockedSharePicker.openPicker()
        }

        // Col 2: Dedicated Call-Room Chat Pane (independent of main window selectedRoomId)
        InCallChatPane {
            id: undockedChatPane
            objectName: "undockedInCallChatPane"
            visible: Boolean(root.appController && root.appController.callChatVisible)
            SplitView.minimumWidth: 280
            SplitView.preferredWidth: 340
            SplitView.maximumWidth: 440
            SplitView.fillHeight: true
            appController: root.appController
            isUndocked: true
        }
    }

    ScreenSharePickerDialog {
        id: undockedSharePicker
        objectName: "undockedScreenSharePickerDialog"
        appController: root.appController
    }
}
