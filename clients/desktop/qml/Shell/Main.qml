import QtQuick 6.8
import QtQuick.Controls
import Alkemio.Clarity
import Alkemio.App

ApplicationWindow {
    id: window

    visible: typeof AlkemioStartMinimized === "undefined" ? true : !AlkemioStartMinimized
    width: (typeof AlkemioInitialWidth !== "undefined" && AlkemioInitialWidth > 0) ? AlkemioInitialWidth : 1280
    height: (typeof AlkemioInitialHeight !== "undefined" && AlkemioInitialHeight > 0) ? AlkemioInitialHeight : 820
    minimumWidth: 860
    minimumHeight: 620
    title: AlkemioApp ? AlkemioApp.windowTitle : ClarityStrings.appName
    color: ClarityTokens.surfaceCanvas

    property bool explicitQuitRequested: false
    property bool quitSavingDialogVisible: false
    property var openDocumentWindows: ({})

    function syncWindowActive() {
        if (AlkemioApp && typeof AlkemioApp.setWindowActive === "function") {
            const isVisibleAndFocused = window.active && window.visible &&
                window.visibility !== Window.Minimized
            AlkemioApp.setWindowActive(isVisibleAndFocused)
        }
    }

    onActiveChanged: syncWindowActive()
    onVisibleChanged: syncWindowActive()
    onVisibilityChanged: syncWindowActive()

    function isTextInputFocused() {
        const item = window.activeFocusItem
        if (!item) return false
        return item instanceof TextInput || item instanceof TextEdit
    }

    readonly property bool activityShortcutsEnabled:
        Boolean(AlkemioApp && AlkemioApp.authState === "ready" &&
                AlkemioApp.activeNavSection === "notifications" &&
                AlkemioApp.callSurfaceMode !== "stage" &&
                !quickSwitcherOverlay.open && !rootLightbox.open &&
                !isTextInputFocused())

    // Modifier chords (`Ctrl+\`, `Ctrl+Shift+D`, `Ctrl+Shift+R`, `Ctrl+[`, `Ctrl+]`) MUST work
    // even while focused inside the docked Memo editor (`WP-M7-1e`); ONLY bare keys (`Escape`, `J`, `K`)
    // are gated on `!isTextInputFocused()`.
    readonly property bool spacesChordShortcutsEnabled:
        Boolean(AlkemioApp && AlkemioApp.authState === "ready" &&
                AlkemioApp.experimentalSpacesEnabled &&
                AlkemioApp.activeNavSection === "spaces" &&
                AlkemioApp.activeSpaceLensId.length > 0 &&
                AlkemioApp.callSurfaceMode !== "stage" &&
                !AlkemioApp.postComposerOpen && !AlkemioApp.spaceSearchOpen && !AlkemioApp.spaceApplyDialogOpen &&
                !quickSwitcherOverlay.open && !rootLightbox.open)

    readonly property bool spacesShortcutsEnabled:
        spacesChordShortcutsEnabled && !isTextInputFocused()

    // Unambiguous single-handler dispatchers for shared chords (`Ctrl+Shift+I` & `Ctrl+Tab`):
    // NEVER register two simultaneously enabled window-wide `Shortcut`s with the same sequence!
    function handleNextFolderOrReturnShortcut() {
        if (!AlkemioApp || AlkemioApp.authState !== "ready") return
        if (AlkemioApp.experimentalSpacesEnabled &&
            AlkemioApp.activeNavSection === "spaces" && AlkemioApp.hasReturnTarget) {
            AlkemioApp.returnToPreviousContext()
        } else {
            AlkemioApp.stepFolder(1)
        }
    }

    function handleInfoOrOutlineShortcut() {
        if (!AlkemioApp || AlkemioApp.authState !== "ready") return
        if (AlkemioApp.experimentalSpacesEnabled &&
            AlkemioApp.activeNavSection === "spaces" && AlkemioApp.activeSpaceLensId.length > 0) {
            AlkemioApp.toggleSpaceOutline()
        } else {
            AlkemioApp.toggleInspector("info")
        }
    }

    Component {
        id: documentWindowComponent
        DocumentWindow {}
    }

    Component {
        id: whiteboardWindowComponent
        WhiteboardWindow {}
    }

    Component {
        id: wopiWindowComponent
        WopiDocumentWindow {}
    }

    Component {
        id: pdfWindowComponent
        PdfDocumentWindow {}
    }

    function openOrFocusDocumentWindow(docId) {
        if (!docId || !AlkemioApp) return
        if (openDocumentWindows[docId]) {
            const existing = openDocumentWindows[docId]
            existing.show()
            existing.raise()
            existing.requestActivate()
            return
        }
        const ctrl = AlkemioApp.documentController(docId)
        if (!ctrl) return
        const kind = (typeof AlkemioApp.documentKind === "function") ? AlkemioApp.documentKind(docId) : "memo"
        const comp = (kind === "pdf")
                     ? pdfWindowComponent
                     : ((kind === "wopi")
                            ? wopiWindowComponent
                            : ((kind === "whiteboard") ? whiteboardWindowComponent : documentWindowComponent))
        const win = comp.createObject(null, {
            appController: AlkemioApp,
            docController: ctrl,
            documentId: docId
        })
        if (!win) return
        const nextMap = Object.assign({}, openDocumentWindows)
        nextMap[docId] = win
        openDocumentWindows = nextMap
        win.show()
        win.raise()
        win.requestActivate()
    }

    function destroyDocumentWindow(docId) {
        if (!openDocumentWindows[docId]) return
        const win = openDocumentWindows[docId]
        const nextMap = Object.assign({}, openDocumentWindows)
        delete nextMap[docId]
        openDocumentWindows = nextMap
        win.destroy()
    }

    function requestQuitWithGuard() {
        if (AlkemioApp && AlkemioApp.hasUnsavedOpenDocuments()) {
            quitSavingDialog.open()
            return
        }
        window.explicitQuitRequested = true
        callWindow.explicitQuitRequested = true
        callWindow.close()
        settingsWindow.close()
        if (AlkemioApp) AlkemioApp.closeAllDocumentWindows()
        Qt.quit()
    }

    // Close-to-tray behavior ONLY when a real system tray icon is available (Slice 4 / WP-UI4).
    // Document windows are independent of the main window (spec §1.2) and stay open on close-to-tray.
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
        function onFocusCallWindowRequested() {
            callWindow.show()
            callWindow.raise()
            callWindow.requestActivate()
        }
        function onAppQuitRequested() {
            window.requestQuitWithGuard()
        }
        function onDocumentWindowRequested(documentId) {
            window.openOrFocusDocumentWindow(documentId)
        }
        function onDocumentWindowClosed(documentId) {
            window.destroyDocumentWindow(documentId)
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

    // Cross-platform desktop `app`-scoped shortcuts (`Qt.WindowShortcut` so focused Memo windows
    // own `memo`-scoped chords like `Ctrl+K`/`Ctrl+E`/`Ctrl+F` with zero conflict).
    Shortcut {
        sequence: ClarityCommands.chord_quickSwitcher
        context: Qt.WindowShortcut
        onActivated: {
            if (!AlkemioApp || AlkemioApp.authState !== "ready") return
            if (quickSwitcherOverlay.open) quickSwitcherOverlay.hide()
            else quickSwitcherOverlay.show("")
        }
    }
    Shortcut {
        objectName: "shortcutNextFolderOrReturn"
        sequence: ClarityCommands.chord_nextFolder
        context: Qt.WindowShortcut
        onActivated: window.handleNextFolderOrReturnShortcut()
    }
    Shortcut {
        sequence: ClarityCommands.chord_previousFolder
        context: Qt.WindowShortcut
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
        objectName: "shortcutToggleInfoOrOutline"
        sequence: ClarityCommands.chord_toggleChatInfo
        context: Qt.WindowShortcut
        onActivated: window.handleInfoOrOutlineShortcut()
    }
    Shortcut {
        sequence: ClarityCommands.chord_openSettings
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") settingsWindow.openToTab("general")
    }
    Shortcut {
        sequence: ClarityCommands.chord_quitApp
        context: Qt.WindowShortcut
        onActivated: window.requestQuitWithGuard()
    }
    Shortcut {
        sequence: "Alt+1"
        context: Qt.WindowShortcut
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.activeNavSection = "chats"
    }
    Shortcut {
        sequence: "Alt+2"
        context: Qt.WindowShortcut
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready") AlkemioApp.activeNavSection = "notifications"
    }
    Shortcut {
        sequence: "Alt+3"
        context: Qt.WindowShortcut
        enabled: Boolean(AlkemioApp && AlkemioApp.experimentalSpacesEnabled)
        onActivated: if (AlkemioApp && AlkemioApp.authState === "ready" && AlkemioApp.experimentalSpacesEnabled) {
            AlkemioApp.activeNavSection = "spaces"
        }
    }

    // ADR-0016 Activity keyboard triage (`scope: "activity"` — active ONLY in Activity without focused text input)
    Shortcut {
        sequences: ClarityCommands.chord_activityNext.split("|")
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.stepNotification(1)
    }
    Shortcut {
        sequences: ClarityCommands.chord_activityPrevious.split("|")
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.stepNotification(-1)
    }
    Shortcut {
        sequences: ["Return", ClarityCommands.chord_activityOpen]
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled && AlkemioApp && AlkemioApp.selectedNotificationId.length > 0
        onActivated: if (AlkemioApp) AlkemioApp.openSelectedNotification(false)
    }
    Shortcut {
        sequences: ["Ctrl+Return", ClarityCommands.chord_activityOpenBrowser]
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled && AlkemioApp && AlkemioApp.selectedNotificationId.length > 0
        onActivated: if (AlkemioApp) AlkemioApp.openSelectedNotification(true)
    }
    Shortcut {
        sequence: ClarityCommands.chord_activityToggleRead
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled && AlkemioApp && AlkemioApp.selectedNotificationId.length > 0
        onActivated: if (AlkemioApp) AlkemioApp.toggleSelectedNotificationRead()
    }
    Shortcut {
        sequence: ClarityCommands.chord_activityMarkAllRead
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.markAllNotificationsRead()
    }
    Shortcut {
        sequence: ClarityCommands.chord_activityClearSelection
        context: Qt.WindowShortcut
        enabled: window.activityShortcutsEnabled && AlkemioApp && AlkemioApp.selectedNotificationId.length > 0
        onActivated: if (AlkemioApp) AlkemioApp.clearNotificationSelection()
    }
    Shortcut {
        objectName: "shortcutActivityRefresh"
        sequence: "Ctrl+R"
        context: Qt.WindowShortcut
        enabled: Boolean(AlkemioApp && AlkemioApp.authState === "ready" &&
                         AlkemioApp.activeNavSection === "notifications" &&
                         !quickSwitcherOverlay.open && !rootLightbox.open)
        onActivated: if (AlkemioApp) AlkemioApp.refreshNotificationsFeed(false)
    }

    // WP-M7-1d/1e Spaces keyboard shortcuts (`scope: "spaces"` — ZERO Qt Shortcut ambiguity:
    // Modifier chords work while editing inside the docked Memo; bare keys (`Esc`/`J`/`K`) stay gated on `!isTextInputFocused()`).
    Shortcut {
        objectName: "shortcutSpacesDiscussion"
        sequence: ClarityCommands.chord_spacesToggleDiscussion
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.toggleSpaceDiscussionForActivePost()
    }
    Shortcut {
        objectName: "shortcutSpacesReviewMode"
        sequence: ClarityCommands.chord_spacesToggleReview
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.toggleSpaceReviewModeForActivePost()
    }
    Shortcut {
        objectName: "shortcutSpacesExitReview"
        sequence: ClarityCommands.chord_spacesExitReview
        context: Qt.WindowShortcut
        enabled: window.spacesShortcutsEnabled && Boolean(AlkemioApp && AlkemioApp.spaceReviewMode)
        onActivated: if (AlkemioApp) AlkemioApp.exitReviewMode()
    }
    Shortcut {
        objectName: "shortcutSpacesReviewNext"
        sequence: "J"
        context: Qt.WindowShortcut
        enabled: window.spacesShortcutsEnabled && Boolean(AlkemioApp && AlkemioApp.spaceReviewMode)
        onActivated: if (AlkemioApp) AlkemioApp.stepSpaceResponse(1)
    }
    Shortcut {
        objectName: "shortcutSpacesReviewPrev"
        sequence: "K"
        context: Qt.WindowShortcut
        enabled: window.spacesShortcutsEnabled && Boolean(AlkemioApp && AlkemioApp.spaceReviewMode)
        onActivated: if (AlkemioApp) AlkemioApp.stepSpaceResponse(-1)
    }
    Shortcut {
        objectName: "shortcutSpacesJourneyBack"
        sequence: ClarityCommands.chord_spacesJourneyBack
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.navigateSpaceJourneyBack()
    }
    Shortcut {
        objectName: "shortcutSpacesDockedMemo"
        sequence: ClarityCommands.chord_spacesToggleDockedMemo
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.toggleDockedMemoForActivePost()
    }
    Shortcut {
        objectName: "shortcutSpacesNextStage"
        sequence: ClarityCommands.chord_spacesNextStage
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.stepSpaceStage(1)
    }
    Shortcut {
        objectName: "shortcutSpacesPrevStage"
        sequence: ClarityCommands.chord_spacesPrevStage
        context: Qt.WindowShortcut
        enabled: window.spacesChordShortcutsEnabled
        onActivated: if (AlkemioApp) AlkemioApp.stepSpaceStage(-1)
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

    // Undocked Pop-Out Call Window (v0.0.4: same live CallVideoHub, Col 1 CallStage + Col 2 InCallChatPane)
    CallWindow {
        id: callWindow
        appController: AlkemioApp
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
            window.syncWindowActive()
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
        } else if (AlkemioInitialScene === "call-remote-share-focus") {
            shellView.showVisualQaCallRemoteShareFocus()
        } else if (AlkemioInitialScene === "call-grid-share-tile") {
            shellView.showVisualQaCallGridShareTile()
        } else if (AlkemioInitialScene === "call-docked-chat") {
            shellView.showVisualQaCallDockedChat()
        } else if (AlkemioInitialScene === "call-undocked-chat") {
            shellView.showVisualQaCallUndockedChat()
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
        } else if (AlkemioInitialScene === "activity-empty-canvas") {
            shellView.showVisualQaActivityEmpty()
        } else if (AlkemioInitialScene === "activity-detail-memo") {
            shellView.showVisualQaActivityMemo()
        } else if (AlkemioInitialScene === "activity-detail-space") {
            shellView.showVisualQaActivitySpace()
        } else if (AlkemioInitialScene === "memo-popout") {
            if (AlkemioApp) {
                AlkemioApp.openDocument(
                    "doc-memo-policy",
                    "memo",
                    "Climate Lab Policy Sprint",
                    "https://alkem.io/climate-lab/collaboration/policy-sprint")
            }
        } else if (AlkemioInitialScene === "whiteboard-viewer" || AlkemioInitialScene === "whiteboard-edit") {
            if (AlkemioApp) {
                AlkemioApp.openDocument(
                    "doc-board-mobility",
                    "whiteboard",
                    "Circular Mobility System Map",
                    "https://alkem.io/circular-cities/collaboration/mobility-map")
                if (AlkemioInitialScene === "whiteboard-edit") {
                    const boardCtrl = AlkemioApp.documentController("doc-board-mobility")
                    if (boardCtrl) {
                        // Select elements to showcase contextual Style Inspector (Teal ring + "Mixed"),
                        // selection box + 8 resize handles + rotate knob, snap guides & calm Saved pill.
                        boardCtrl.sendSimpleCommand("selectAll")
                    }
                    const boardWin = openDocumentWindows["doc-board-mobility"]
                    if (boardWin) {
                        boardWin.minimapVisible = true
                        boardWin.openFindBar("Pilot", false)
                    }
                }
            }
        } else if (AlkemioInitialScene === "contact-info") {
            shellView.showVisualQaContactInfo()
        } else if (AlkemioInitialScene === "group-info") {
            shellView.showVisualQaGroupInfo()
        } else if (AlkemioInitialScene === "spaces-switcher") {
            shellView.showVisualQaSpacesSwitcher()
        } else if (AlkemioInitialScene === "spaces-lens-outline") {
            shellView.showVisualQaSpacesLensOutline()
        } else if (AlkemioInitialScene === "spaces-poll-quote") {
            shellView.showVisualQaSpacesPollQuote()
        } else if (AlkemioInitialScene === "spaces-review-mode") {
            shellView.showVisualQaSpacesReviewMode()
        } else if (AlkemioInitialScene === "spaces-sidebar-switcher") {
            shellView.showVisualQaSpacesSidebarSwitcher()
        } else if (AlkemioInitialScene === "activity-briefing") {
            shellView.showVisualQaActivityBriefing()
        } else if (AlkemioInitialScene === "activity-briefing-expanded") {
            shellView.showVisualQaActivityBriefingExpanded()
        } else if (AlkemioInitialScene === "activity-office-pdf") {
            if (AlkemioApp) {
                AlkemioApp.activeNavSection = "notifications"
                AlkemioApp.seedActivityOfficeAndPdfForDemo()
                AlkemioApp.selectNotification("notif-pdf-brief")
            }
        } else if (AlkemioInitialScene === "activity-office-detail") {
            if (AlkemioApp) {
                AlkemioApp.activeNavSection = "notifications"
                AlkemioApp.seedActivityOfficeAndPdfForDemo()
                AlkemioApp.selectNotification("notif-office-budget")
            }
        } else if (AlkemioInitialScene === "activity-grouped-collapsed" ||
                   AlkemioInitialScene === "activity-grouped-expanded") {
            if (AlkemioApp) {
                AlkemioApp.activeNavSection = "notifications"
                AlkemioApp.seedGroupedActivityRepliesForDemo()
                if (AlkemioInitialScene === "activity-grouped-expanded" && AlkemioApp.notifications) {
                    const entries = AlkemioApp.notifications.briefingEntries
                    for (let i = 0; i < entries.length; ++i) {
                        if (entries[i].entryType === "group" && entries[i].groupId) {
                            AlkemioApp.notifications.setGroupExpanded(String(entries[i].groupId), true)
                            break
                        }
                    }
                }
                AlkemioApp.selectNotification("notif-reply-group-1")
            }
        } else if (AlkemioInitialScene === "spaces-docked-memo") {
            shellView.showVisualQaSpacesDockedMemo()
        } else if (AlkemioInitialScene === "spaces-post-composer") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-coastal")
                AlkemioApp.seedDraftsForDemo()
                AlkemioApp.openDraftInComposer("draft-coastal-failed")
            }
        } else if (AlkemioInitialScene === "spaces-drafts-strip") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-coastal")
                AlkemioApp.seedDraftsForDemo()
                AlkemioApp.selectSpacePost("post-coastal-callout")
            }
        } else if (AlkemioInitialScene === "spaces-add-response") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-coastal")
                AlkemioApp.selectSpacePost("post-coastal-callout")
                AlkemioApp.openNewResponseComposer("post-coastal-callout", "text")
            }
        } else if (AlkemioInitialScene === "spaces-reactions-watch") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-coastal")
                AlkemioApp.selectSpacePost("post-coastal-callout")
                AlkemioApp.openSpaceDiscussion("room-post-callout-comments", "Pilot location proposals", "comments")
                AlkemioApp.toggleRoomWatched("room-post-callout-comments", "space-coastal", "comments", "Pilot location proposals")
            }
        } else if (AlkemioInitialScene === "spaces-scoped-search") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-coastal")
                AlkemioApp.runSpaceSearch("pilot", "space", "", false)
                AlkemioApp.openSpaceSearch("space")
            }
        } else if (AlkemioInitialScene === "spaces-apply-form") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.activateSpaceLens("space-watershed")
                AlkemioApp.openSpaceApplyDialog("space-watershed")
            }
        } else if (AlkemioInitialScene === "spaces-forum") {
            if (AlkemioApp) {
                AlkemioApp.updatePreference("experimentalSpacesEnabled", true)
                AlkemioApp.activeNavSection = "spaces"
                AlkemioApp.openPlatformForum("cat-forum-discussions")
                AlkemioApp.selectSpacePost("post-forum-disc-1")
                AlkemioApp.openSpaceDiscussion("room-forum-disc-1", "Cross-harbor sensor calibration standards", "comments")
            }
        } else if (AlkemioInitialScene === "pdf-popout") {
            if (AlkemioApp) {
                AlkemioApp.openDocument(
                    "doc-pdf-brief",
                    "pdf",
                    "Coastal Adaptation Grant Brief.pdf",
                    "https://alkem.io/coastal/documents/doc-pdf-brief",
                    "room-doc-pdf-brief")
                const pdfCtrl = AlkemioApp.documentController("doc-pdf-brief")
                if (pdfCtrl && pdfCtrl.discussion) {
                    pdfCtrl.discussion.visible = true
                }
            }
        } else if (AlkemioInitialScene === "wopi-office" || AlkemioInitialScene === "wopi-office-readonly") {
            if (AlkemioApp) {
                const isRo = (AlkemioInitialScene === "wopi-office-readonly")
                const docId = isRo ? "doc-office-readonly" : "doc-office-budget"
                const title = isRo ? "Municipal Grant Cap" : "Q3 Pilot Budget"
                AlkemioApp.openWopiDocument(
                    docId,
                    "office_sheet",
                    title,
                    "https://alkem.io/coastal/documents/q3-pilot-budget",
                    "room-doc-office-budget")
                const wopiCtrl = AlkemioApp.documentController(docId)
                if (wopiCtrl) {
                    wopiCtrl.discussionVisible = true
                }
            }
        }
    }

    // Non-blocking Quit-while-saving guard (spec §1.7: no hidden timeout; user decides)
    ClarityDialog {
        id: quitSavingDialog
        width: 400
        title: ClarityStrings.docQuitSaving

        Column {
            width: parent.width
            spacing: ClarityTokens.space_s16

            Text {
                width: parent.width
                text: ClarityStrings.docQuitHint
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
            }

            Row {
                anchors.right: parent.right
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    variant: "secondary"
                    text: ClarityStrings.signinCancel
                    onClicked: quitSavingDialog.close()
                }

                ClarityButton {
                    variant: "primary"
                    text: ClarityStrings.docQuitNow
                    onClicked: {
                        quitSavingDialog.close()
                        window.explicitQuitRequested = true
                        callWindow.explicitQuitRequested = true
                        callWindow.close()
                        settingsWindow.close()
                        if (AlkemioApp) AlkemioApp.closeAllDocumentWindows()
                        Qt.quit()
                    }
                }
            }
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
