import QtQuick
import QtQuick.Controls
import Alkemio.Clarity
import Alkemio.App

ApplicationWindow {
    id: window

    visible: true
    width: 1280
    height: 820
    minimumWidth: 1040
    minimumHeight: 620
    title: AlkemioApp ? AlkemioApp.windowTitle : Strings.appName
    color: Clarity.surfaceCanvas

    // Sync Clarity singleton theme tokens from AlkemioApp (OS portal + user override)
    Binding {
        target: Clarity
        property: "darkMode"
        value: AlkemioApp ? AlkemioApp.darkMode : false
    }
    Binding {
        target: Clarity
        property: "highContrast"
        value: AlkemioApp ? AlkemioApp.highContrast : false
    }
    Binding {
        target: Clarity
        property: "reducedMotion"
        value: AlkemioApp ? AlkemioApp.reducedMotion : false
    }

    // Cross-platform desktop shortcuts bound from generated `Commands`
    Shortcut {
        sequence: Commands.nextChat
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectNextRoom(1)
    }
    Shortcut {
        sequence: Commands.previousChat
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectNextRoom(-1)
    }
    Shortcut {
        sequence: Commands.toggleChatInfo
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.toggleInspector("info")
    }
    Shortcut {
        sequence: Commands.quitApp
        onActivated: Qt.quit()
    }

    SignInView {
        anchors.fill: parent
        visible: !AlkemioApp || AlkemioApp.authState !== "ready"
        appController: AlkemioApp
    }

    MessengerShell {
        anchors.fill: parent
        visible: AlkemioApp && AlkemioApp.authState === "ready"
        appController: AlkemioApp
    }

    // Non-blocking auto-dismissing Clarity toast banner (Clarity §3.9)
    ClarityCard {
        id: toastCard
        visible: AlkemioApp && AlkemioApp.hasToast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Clarity.s20
        width: Math.min(480, toastRow.implicitWidth + Clarity.s24)
        height: Math.max(40, toastRow.implicitHeight + Clarity.s16)
        surfaceColor: Clarity.surfaceOverlay
        cornerRadius: Clarity.r14
        elevation: 2
        z: 100

        Row {
            id: toastRow
            anchors.centerIn: parent
            spacing: Clarity.s12

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: AlkemioApp ? AlkemioApp.toastMessage : ""
                color: Clarity.textPrimary
                font.pixelSize: Clarity.fontBodySmallSize
            }

            ClarityButton {
                variant: "icon"
                implicitWidth: 24
                implicitHeight: 24
                iconName: "x"
                accessibleLabel: Strings.inspectorClose
                onClicked: if (AlkemioApp) AlkemioApp.dismissToast()
            }
        }
    }
}
