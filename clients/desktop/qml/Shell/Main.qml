import QtQuick 6.8
import QtQuick.Controls
import Alkemio.Clarity
import Alkemio.App

ApplicationWindow {
    id: window

    visible: typeof AlkemioStartMinimized === "undefined" ? true : !AlkemioStartMinimized
    width: (typeof AlkemioInitialWidth !== "undefined" && AlkemioInitialWidth > 0) ? AlkemioInitialWidth : 1280
    height: (typeof AlkemioInitialHeight !== "undefined" && AlkemioInitialHeight > 0) ? AlkemioInitialHeight : 820
    minimumWidth: 1040
    minimumHeight: 620
    title: AlkemioApp ? AlkemioApp.windowTitle : ClarityStrings.appName
    color: ClarityTokens.surfaceCanvas

    property bool explicitQuitRequested: false

    // Close-to-tray behavior ONLY when a real system tray icon is available (Slice 4 / WP-UI4).
    // On real close/exit, also close standalone SettingsWindow so no orphan window remains.
    onClosing: (close) => {
        if (!explicitQuitRequested && AlkemioApp && AlkemioApp.authState === "ready" &&
            AlkemioApp.closeToTray && AlkemioApp.trayAvailable) {
            close.accepted = false
            window.hide()
            return
        }
        settingsWindow.close()
    }

    Connections {
        target: AlkemioApp
        function onAuthStateChanged() {
            if (!AlkemioApp || AlkemioApp.authState !== "ready") {
                settingsWindow.close()
            }
        }
        function onAppearanceChanged() {
            if (AlkemioApp) {
                AlkemioApp.syncNativeWindowTheme(window)
            }
        }
        function onWindowActivateRequested() {
            window.show()
            window.raise()
            window.requestActivate()
        }
        function onAppQuitRequested() {
            window.explicitQuitRequested = true
            settingsWindow.close()
            Qt.quit()
        }
    }

    // Sync generated `ClarityTokens` & runtime `Clarity` from OS/user theme preferences.
    Binding {
        target: ClarityTokens
        property: "dark"
        value: AlkemioApp ? AlkemioApp.darkMode : false
    }
    Binding {
        target: ClarityTokens
        property: "highContrast"
        value: AlkemioApp ? AlkemioApp.highContrast : false
    }
    Binding {
        target: Clarity
        property: "reducedMotion"
        value: AlkemioApp ? AlkemioApp.reducedMotion : false
    }

    // Cross-platform desktop shortcuts bound directly from generated `ClarityCommands`
    Shortcut {
        sequence: ClarityCommands.chord_quickSwitcher
        onActivated: {
            if (!AlkemioApp || AlkemioApp.authState !== "ready") return
            if (quickSwitcherOverlay.open) quickSwitcherOverlay.hide()
            else quickSwitcherOverlay.show("")
        }
    }
    Shortcut {
        sequence: ClarityCommands.chord_nextFolder
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.stepFolder(1)
    }
    Shortcut {
        sequence: ClarityCommands.chord_previousFolder
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.stepFolder(-1)
    }
    Shortcut {
        sequence: "Ctrl+1"
        enabled: !rootLightbox.open
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(0)
    }
    Shortcut {
        sequence: "Ctrl+2"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(1)
    }
    Shortcut {
        sequence: "Ctrl+3"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(2)
    }
    Shortcut {
        sequence: "Ctrl+4"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(3)
    }
    Shortcut {
        sequence: "Ctrl+5"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(4)
    }
    Shortcut {
        sequence: "Ctrl+6"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(5)
    }
    Shortcut {
        sequence: "Ctrl+7"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(6)
    }
    Shortcut {
        sequence: "Ctrl+8"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(7)
    }
    Shortcut {
        sequence: "Ctrl+9"
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectFolderByIndex(8)
    }
    Shortcut {
        sequence: ClarityCommands.chord_nextChat
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectNextRoom(1)
    }
    Shortcut {
        sequence: ClarityCommands.chord_previousChat
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.selectNextRoom(-1)
    }
    Shortcut {
        sequence: ClarityCommands.chord_toggleChatInfo
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.toggleInspector("info")
    }
    Shortcut {
        sequence: ClarityCommands.chord_openSettings
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") settingsWindow.openToTab("general")
    }
    Shortcut {
        sequence: ClarityCommands.chord_quitApp
        onActivated: {
            window.explicitQuitRequested = true
            Qt.quit()
        }
    }

    SignInView {
        anchors.fill: parent
        visible: !AlkemioApp || AlkemioApp.authState !== "ready"
        appController: AlkemioApp
    }

    MessengerShell {
        id: shellView
        anchors.fill: parent
        visible: AlkemioApp && AlkemioApp.authState === "ready"
        appController: AlkemioApp
        onOpenLightboxRequested: (items, idx) => rootLightbox.openAt(items, idx)
        onOpenQuickSwitcherRequested: quickSwitcherOverlay.show("")
        onOpenSettingsRequested: (tabId) => settingsWindow.openToTab(tabId)
    }

    // Separate non-modal Settings Window (`Ctrl+,`, Slice 4 / WP-UI4)
    SettingsDialog {
        id: settingsWindow
        objectName: "settingsWindow"
        appController: AlkemioApp
        onNewFolderRequested: {
            window.show()
            window.raise()
            shellView.openNewFolderDialog()
        }
        onEditFolderRequested: (folderId) => {
            window.show()
            window.raise()
            shellView.openEditFolderDialog(folderId)
        }
        onEditProfileRequested: {
            window.show()
            window.raise()
            window.requestActivate()
            shellView.openProfileEditor()
        }
    }

    // In-window 640 px Quick Switcher Palette (`Ctrl+K`, Clarity §3.9 & §6.9)
    QuickSwitcherOverlay {
        id: quickSwitcherOverlay
        objectName: "quickSwitcherOverlay"
        appController: AlkemioApp
    }

    // Full-window Media Lightbox overlay (opened interactively or via `--scene lightbox` visual QA)
    MediaLightboxOverlay {
        id: rootLightbox
        objectName: "rootLightbox"
    }

    Component.onCompleted: {
        if (AlkemioApp) {
            AlkemioApp.syncNativeWindowTheme(window)
        }
        if (typeof AlkemioInitialScene === "undefined") return
        if (AlkemioInitialScene === "lightbox" || AlkemioInitialScene === "lightbox-zoom") {
            rootLightbox.openAt([
                {
                    mediaKind: "image",
                    source: "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png",
                    width: 512,
                    height: 512,
                    senderName: "Maya Lin",
                    senderMonogram: "ML",
                    senderColorIndex: 1,
                    dateText: "Today · 16:52",
                    caption: "Alkemio Clarity desktop mark"
                },
                {
                    mediaKind: "image",
                    source: "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png",
                    width: 512,
                    height: 512,
                    senderName: "Liam Patel",
                    senderMonogram: "LP",
                    senderColorIndex: 2,
                    dateText: "Yesterday · 14:10",
                    caption: "Design preview"
                }
            ], 0)
            if (AlkemioInitialScene === "lightbox-zoom") {
                rootLightbox.setZoom(2.5)
            }
        } else if (AlkemioInitialScene === "reactor") {
            shellView.showVisualQaReactorAndHover()
        } else if (AlkemioInitialScene === "folders") {
            shellView.showVisualQaCustomFolders()
        } else if (AlkemioInitialScene === "quickswitcher") {
            quickSwitcherOverlay.show("")
        } else if (AlkemioInitialScene === "foldereditor") {
            shellView.showVisualQaFolderEditor()
        } else if (AlkemioInitialScene === "settings-general") {
            settingsWindow.openToTab("general")
        } else if (AlkemioInitialScene === "settings-notifications") {
            settingsWindow.openToTab("notifications")
        } else if (AlkemioInitialScene === "settings-privacy-account") {
            settingsWindow.openToTab("privacy")
        } else if (AlkemioInitialScene === "profile-edit-avatar") {
            shellView.showVisualQaProfileEditor()
        } else if (AlkemioInitialScene === "inspector-shared-media") {
            shellView.showVisualQaInspectorShared("media")
        } else if (AlkemioInitialScene === "inspector-shared-links") {
            shellView.showVisualQaInspectorShared("links")
        } else if (AlkemioInitialScene === "call-stage-grid") {
            shellView.showVisualQaCallStageGrid()
        } else if (AlkemioInitialScene === "call-stage-devices") {
            shellView.showVisualQaCallStageDevices()
        } else if (AlkemioInitialScene === "call-stage-share-focus") {
            shellView.showVisualQaCallStageShareFocus()
        } else if (AlkemioInitialScene === "call-minimized-incoming") {
            shellView.showVisualQaCallMinimizedAndIncoming()
        } else if (AlkemioInitialScene === "inspector-rich-thread") {
            shellView.showVisualQaRichThread()
        } else if (AlkemioInitialScene === "composer-emoji-mentions") {
            shellView.showVisualQaComposerEmojiMentions()
        } else if (AlkemioInitialScene === "read-by-popover") {
            shellView.showVisualQaReadByPopover()
        } else if (AlkemioInitialScene === "read-by-context-menu") {
            shellView.showVisualQaReadByContextMenu()
        } else if (AlkemioInitialScene === "unified-quote-reply") {
            shellView.showVisualQaUnifiedQuoteReply()
        } else if (AlkemioInitialScene === "reordered-folders") {
            shellView.showVisualQaReorderedFolders()
        } else if (AlkemioInitialScene === "notifications-feed") {
            shellView.showVisualQaNotificationsFeed()
        } else if (AlkemioInitialScene === "contact-info") {
            shellView.showVisualQaContactInfo()
        } else if (AlkemioInitialScene === "group-info") {
            shellView.showVisualQaGroupInfo()
        }
    }

    ClarityCard {
        id: toastCard
        visible: AlkemioApp && AlkemioApp.hasToast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: ClarityTokens.space_s20
        width: Math.min(560, Math.max(260, toastMessageText.implicitWidth + 64))
        height: Math.max(40, toastMessageText.implicitHeight + ClarityTokens.space_s16)
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 2
        z: 300

        Row {
            id: toastRow
            anchors.fill: parent
            anchors.leftMargin: ClarityTokens.space_s16
            anchors.rightMargin: ClarityTokens.space_s12
            spacing: ClarityTokens.space_s12

            Text {
                id: toastMessageText
                width: parent.width - 24 - parent.spacing
                anchors.verticalCenter: parent.verticalCenter
                text: AlkemioApp ? AlkemioApp.toastMessage : ""
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
            }

            ClarityButton {
                variant: "icon"
                anchors.verticalCenter: parent.verticalCenter
                implicitWidth: 24
                implicitHeight: 24
                iconSource: ClarityIcons.actionClose
                accessibleLabel: ClarityStrings.inspectorClose
                onClicked: if (AlkemioApp) AlkemioApp.dismissToast()
            }
        }
    }
}
