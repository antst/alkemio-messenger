import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity
import Alkemio.App

// Pop-out Native Collaborative Memo Window (`WP-COLLAB-1b`):
// - Independent top-level OS Window (survives main window close-to-tray)
// - 52 px Clarity Header (kind icon, click-to-rename title, presence stack, status pill, export/overflow)
// - All 11 inline non-modal recovery banners (spec §1.6)
// - Window-scoped `memo` shortcuts (`Qt.WindowShortcut`) so `Ctrl+K`/`Ctrl+E`/`Ctrl+F` never clash with `app` scope
// - Instant close with background drain (blocking dialog ONLY when edits cannot be saved/journaled)
Window {
    id: root

    objectName: "documentWindow"
    property var appController: null
    property var docController: null
    property string documentId: ""

    property bool renamingTitle: false
    property bool confirmDeleteVisible: false
    property bool unsavedDialogVisible: false
    property bool forceCloseApproved: false
    property bool presencePopoverVisible: false
    property bool attachedDiscussionOpen: false
    readonly property string attachedDiscussionRoomId:
        (appController && typeof appController.documentDiscussionRoomId === "function" && documentId.length > 0)
        ? appController.documentDiscussionRoomId(documentId) : ""

    visible: true
    flags: Qt.Window
    modality: Qt.NonModal
    width: 780
    height: 900
    minimumWidth: 420
    minimumHeight: 360
    color: ClarityTokens.surfaceCanvas
    title: docController ? (docController.title + " — " + ClarityStrings.appName) : ClarityStrings.docKindMemo

    onActiveChanged: {
        if (active && docController) {
            docController.refreshDocumentInfo()
        }
    }

        onClosing: (close) => {
            if (!forceCloseApproved && docController && docController.closingBlocked) {
                close.accepted = false
                unsavedDialog.open()
                return
            }
            if (appController && documentId.length > 0) {
                appController.closeDocumentWindow(documentId)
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
            if (root.visible && root.appController && typeof root.appController.syncNativeWindowTheme === "function") {
                root.appController.syncNativeWindowTheme(root)
            }
        }
    }

    // ---- Window-scoped `memo` commands (`Qt.WindowShortcut`, zero clash with `app` scope) ----
    Shortcut { sequence: ClarityCommands.chord_formatBold; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("bold") }
    Shortcut { sequence: ClarityCommands.chord_formatItalic; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("italic") }
    Shortcut { sequence: ClarityCommands.chord_formatUnderline; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("underline") }
    Shortcut { sequence: ClarityCommands.chord_memoStrikethrough; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("strike") }
    Shortcut { sequence: ClarityCommands.chord_memoInlineCode; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("code") }
    Shortcut { sequence: ClarityCommands.chord_memoHighlight; context: Qt.WindowShortcut; onActivated: memoView.toggleMarkOnSelection("highlight") }
    Shortcut { sequence: ClarityCommands.chord_memoLink; context: Qt.WindowShortcut; onActivated: memoView.openLinkPopover() }
    Shortcut { sequence: ClarityCommands.chord_memoParagraph; context: Qt.WindowShortcut; onActivated: memoView.applyBlockStyleAtCaret("paragraph", 0) }
    Shortcut { sequence: ClarityCommands.chord_memoBulletList; context: Qt.WindowShortcut; onActivated: memoView.applyBlockStyleAtCaret("bulletList", 0) }
    Shortcut { sequence: ClarityCommands.chord_memoNumberedList; context: Qt.WindowShortcut; onActivated: memoView.applyBlockStyleAtCaret("orderedList", 0) }
    Shortcut { sequence: ClarityCommands.chord_memoQuote; context: Qt.WindowShortcut; onActivated: memoView.applyBlockStyleAtCaret("blockquote", 0) }
    Shortcut { sequence: ClarityCommands.chord_memoCodeBlock; context: Qt.WindowShortcut; onActivated: memoView.applyBlockStyleAtCaret("codeBlock", 0) }
    Shortcut { sequence: ClarityCommands.chord_memoFind; context: Qt.WindowShortcut; onActivated: memoView.openFind() }
    Shortcut { sequence: ClarityCommands.chord_docUndo; context: Qt.WindowShortcut; onActivated: if (root.docController) root.docController.undo() }
    Shortcut { sequence: "Ctrl+Shift+Z"; context: Qt.WindowShortcut; onActivated: if (root.docController) root.docController.redo() }
    Shortcut { sequence: "Ctrl+Y"; context: Qt.WindowShortcut; onActivated: if (root.docController) root.docController.redo() }
    Shortcut {
        sequence: ClarityCommands.chord_docExportPdf
        context: Qt.WindowShortcut
        onActivated: root.exportPdfInteractive()
    }
    Shortcut { sequence: ClarityCommands.chord_closeWindow; context: Qt.WindowShortcut; onActivated: root.close() }

    function exportMarkdownInteractive() {
        if (!appController || !docController) return
        const baseName = (docController.title || "memo").replace(/[^a-zA-Z0-9._-]+/g, "-")
        const dest = appController.promptSaveDocumentFile(baseName + ".md", "Markdown (*.md)")
        if (dest && dest.length > 0) {
            docController.exportMarkdownToFile(dest)
        }
    }

    function exportPdfInteractive() {
        if (!appController || !docController) return
        const baseName = (docController.title || "memo").replace(/[^a-zA-Z0-9._-]+/g, "-")
        const dest = appController.promptSaveDocumentFile(baseName + ".pdf", "PDF Document (*.pdf)")
        if (dest && dest.length > 0) {
            docController.exportPdfToFile(dest)
        }
    }

    // Helper: calm status pill presentation matching `client-web` & Apple (`d180453`):
    // - While online (`live`), show calm "Saved" during normal 2-5s background DB flushes (`saving`/`unconfirmed`).
    // - Keep "Saving…" for `draining` when closing with unsaved edits, "Saving is taking longer than usual…" for `delayed`.
    readonly property bool isDrainingUnsaved:
        docController && docController.phase === "draining" && docController.hasUnsavedEdits &&
        (docController.saveState === "saving" || docController.saveState === "unconfirmed")

    readonly property string statusLabel: {
        if (!docController) return ClarityStrings.docStatusConnecting
        if (docController.closingBlocked || docController.banner === "documentDeleted" || docController.banner === "unavailable") {
            return ClarityStrings.docStatusProblem
        }
        if (docController.viewOnly || docController.banner === "singleEditor" || docController.banner === "noEditPermission") {
            return ClarityStrings.docStatusViewOnly
        }
        if (docController.phase === "connecting") return ClarityStrings.docStatusConnecting
        if (docController.phase === "loading") return ClarityStrings.docStatusLoading
        if (docController.phase === "reconnecting") return ClarityStrings.docStatusReconnecting
        if (docController.phase === "offline") return ClarityStrings.docStatusOffline
        if (docController.saveState === "delayed") return ClarityStrings.docStatusSaveDelayed
        if (isDrainingUnsaved) return ClarityStrings.docStatusSaving
        return ClarityStrings.docStatusSaved
    }

    readonly property string statusIcon: {
        if (!docController) return ClarityIcons.statusRefresh
        if (docController.closingBlocked || docController.banner === "documentDeleted" || docController.banner === "unavailable") {
            return ClarityIcons.statusAlert
        }
        if (docController.viewOnly || docController.banner === "singleEditor" || docController.banner === "noEditPermission") {
            return ClarityIcons.docViewOnly
        }
        if (docController.phase === "connecting" || docController.phase === "loading" || docController.phase === "reconnecting") {
            return ClarityIcons.statusRefresh
        }
        if (docController.phase === "offline") return ClarityIcons.docOffline
        if (docController.saveState === "delayed") return ClarityIcons.docSaveDelayed
        if (isDrainingUnsaved) return ClarityIcons.docSaving
        return ClarityIcons.docSaved
    }

    readonly property color statusColor: {
        if (!docController) return ClarityTokens.textSecondary
        if (docController.closingBlocked || docController.banner === "documentDeleted" || docController.banner === "unavailable") {
            return ClarityTokens.danger
        }
        if (docController.phase === "offline" || docController.saveState === "delayed") {
            return ClarityTokens.warning
        }
        return ClarityTokens.textSecondary
    }

    // Helper: inline banner message (all 11 rows of spec §1.6)
    readonly property string bannerKey: docController ? docController.banner : ""
    readonly property string bannerText: {
        switch (bannerKey) {
        case "documentDeleted": return ClarityStrings.docBannerDeleted
        case "unavailable": return ClarityStrings.docBannerUnavailable
        case "editsNotSaved": return ClarityStrings.docBannerNotSaved
        case "sizeLimit": return ClarityStrings.docBannerSizeLimit
        case "contentRefused": return ClarityStrings.docBannerChangeRefused
        case "accessChangedWithLocalEdits": return ClarityStrings.docBannerAccessChanged
        case "singleEditor": return ClarityStrings.docBannerSingleEditor
        case "noEditPermission": return ClarityStrings.docBannerNoEditAccess
        case "roomFull": return ClarityStrings.docBannerFull
        case "offline": return ClarityStrings.docBannerOffline
        case "journalRestored": return ClarityStrings.docBannerRestored
        default: return ""
        }
    }
    readonly property bool bannerIsDanger:
        bannerKey === "documentDeleted" || bannerKey === "unavailable" ||
        bannerKey === "editsNotSaved" || bannerKey === "sizeLimit" ||
        bannerKey === "contentRefused" || bannerKey === "accessChangedWithLocalEdits"

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ---- 52 px Clarity Window Header Band ----
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s12

                ClarityIcon {
                    iconUrl: ClarityIcons.docMemo
                    size: 16
                    color: ClarityTokens.accent
                }

                // Title (click-to-rename when canRename) + Context Caption
                ColumnLayout {
                    spacing: 1
                    Layout.maximumWidth: 320

                    Text {
                        visible: !root.renamingTitle
                        text: root.docController ? root.docController.title : ClarityStrings.docKindMemo
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        elide: Text.ElideRight
                        Layout.fillWidth: true

                        MouseArea {
                            anchors.fill: parent
                            enabled: root.docController && root.docController.canRename
                            cursorShape: enabled ? Qt.IBeamCursor : Qt.ArrowCursor
                            onClicked: {
                                root.renamingTitle = true
                                renameField.text = root.docController ? root.docController.title : ""
                                renameField.forceActiveFocus()
                                renameField.selectAll()
                            }
                        }
                    }

                    TextField {
                        id: renameField
                        visible: root.renamingTitle
                        Layout.fillWidth: true
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        padding: 2
                        background: Rectangle {
                            radius: ClarityTokens.radius_r4
                            color: ClarityTokens.surfaceRaised
                            border.width: 1
                            border.color: ClarityTokens.accent
                        }
                        Keys.onReturnPressed: {
                            if (root.docController) root.docController.renameTitle(text)
                            root.renamingTitle = false
                        }
                        Keys.onEscapePressed: root.renamingTitle = false
                        onEditingFinished: {
                            if (root.renamingTitle && root.docController) {
                                root.docController.renameTitle(text)
                                root.renamingTitle = false
                            }
                        }
                    }

                    Text {
                        text: root.docController ? root.docController.contextLine : ClarityStrings.docKindMemo
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                }

                Item { Layout.fillWidth: true }

                // Presence Stack (up to 5 avatars at 28 px with 2 px collaborator color ring + "+N")
                Row {
                    id: presenceStack
                    spacing: -6
                    visible: root.docController && root.docController.collaborators.length > 0

                    Repeater {
                        model: root.docController ? root.docController.collaborators.slice(0, 5) : []
                        delegate: Rectangle {
                            required property var modelData
                            width: ClarityTokens.avatar_compact
                            height: ClarityTokens.avatar_compact
                            radius: width / 2
                            color: modelData.color || ClarityTokens.accent
                            border.width: 2
                            border.color: ClarityTokens.surfaceCanvas

                            Text {
                                anchors.centerIn: parent
                                text: {
                                    const parts = (modelData.name || "?").trim().split(/\s+/)
                                    if (parts.length >= 2) {
                                        return (parts[0].charAt(0) + parts[parts.length - 1].charAt(0)).toUpperCase()
                                    }
                                    return (modelData.name || "?").slice(0, 2).toUpperCase()
                                }
                                color: "#FFFFFF"
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.presencePopoverVisible = !root.presencePopoverVisible
                            }
                        }
                    }

                    Rectangle {
                        visible: root.docController && root.docController.collaborators.length > 5
                        width: ClarityTokens.avatar_compact
                        height: ClarityTokens.avatar_compact
                        radius: width / 2
                        color: ClarityTokens.surfaceRaised
                        border.width: 2
                        border.color: ClarityTokens.surfaceCanvas

                        Text {
                            anchors.centerIn: parent
                            text: root.docController ? ("+" + (root.docController.collaborators.length - 5)) : ""
                            color: ClarityTokens.textSecondary
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                        }
                    }
                }

                // Status Pill (spec §1.5)
                Row {
                    id: statusPill
                    objectName: "docStatusPill"
                    spacing: ClarityTokens.space_s4

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: root.statusIcon
                        size: 14
                        color: root.statusColor
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.statusLabel
                        color: root.statusColor
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }

                // Share / Export + Overflow Menu
                ClarityButton {
                    variant: "icon"
                    iconSource: ClarityIcons.docExport
                    accessibleLabel: ClarityStrings.docExportPdf
                    onClicked: root.exportPdfInteractive()
                }

                ClarityButton {
                    variant: "icon"
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    onClicked: overflowMenu.popup()

                    Menu {
                        id: overflowMenu
                        MenuItem {
                            enabled: root.docController && root.docController.canRename
                            text: ClarityStrings.docRename
                            onTriggered: {
                                root.renamingTitle = true
                                renameField.text = root.docController ? root.docController.title : ""
                                renameField.forceActiveFocus()
                                renameField.selectAll()
                            }
                        }
                        MenuItem {
                            enabled: root.docController && root.docController.browserUrl.length > 0
                            text: ClarityStrings.docCopyLink
                            onTriggered: if (root.docController) root.docController.copyLinkToClipboard()
                        }
                        MenuItem {
                            enabled: root.docController && root.docController.browserUrl.length > 0
                            text: ClarityStrings.docOpenInBrowser
                            onTriggered: if (root.docController && root.appController) root.appController.openExternalUrl(root.docController.browserUrl)
                        }
                        MenuSeparator {}
                        MenuItem {
                            text: ClarityStrings.docExportPdf
                            onTriggered: root.exportPdfInteractive()
                        }
                        MenuItem {
                            text: ClarityStrings.docExportMarkdown
                            onTriggered: root.exportMarkdownInteractive()
                        }
                        MenuItem {
                            text: ClarityStrings.memoFind
                            onTriggered: memoView.openFind()
                        }
                        MenuItem {
                            visible: root.attachedDiscussionRoomId.length > 0
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesDiscussion
                            onTriggered: {
                                root.attachedDiscussionOpen = !root.attachedDiscussionOpen
                                if (root.appController) {
                                    if (root.attachedDiscussionOpen) {
                                        root.appController.openSpaceDiscussion(
                                            root.attachedDiscussionRoomId,
                                            root.docController ? root.docController.title : ClarityStrings.spacesDiscussion,
                                            "comments")
                                    } else {
                                        root.appController.closeSpaceDiscussion()
                                    }
                                }
                            }
                        }
                        MenuSeparator { visible: root.docController && root.docController.canDelete }
                        MenuItem {
                            visible: root.docController && root.docController.canDelete
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.docDelete
                            onTriggered: deleteConfirmDialog.open()
                        }
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // ---- Single Inline Recovery Banner (all 11 rows of spec §1.6) ----
        Rectangle {
            id: recoveryBanner
            objectName: "docRecoveryBanner"
            visible: root.bannerText.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_docBannerHeight
            color: ClarityTokens.surfaceRaised

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.statusAlert
                    size: 15
                    color: root.bannerIsDanger ? ClarityTokens.danger : ClarityTokens.warning
                }

                Text {
                    Layout.fillWidth: true
                    text: root.bannerText
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    elide: Text.ElideRight
                }

                ClarityButton {
                    visible: root.bannerKey === "documentDeleted" || root.bannerKey === "editsNotSaved" ||
                             root.bannerKey === "sizeLimit" || root.bannerKey === "accessChangedWithLocalEdits"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionExportMine
                    onClicked: root.exportMarkdownInteractive()
                }

                ClarityButton {
                    visible: root.bannerKey === "editsNotSaved" || root.bannerKey === "sizeLimit" ||
                             root.bannerKey === "contentRefused"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionReloadSaved
                    onClicked: if (root.docController) root.docController.reloadSaved()
                }

                ClarityButton {
                    visible: root.bannerKey === "unavailable"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docOpenInBrowser
                    onClicked: if (root.docController && root.appController) root.appController.openExternalUrl(root.docController.browserUrl)
                }

                ClarityButton {
                    visible: root.bannerKey === "singleEditor"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionTryAgain
                    onClicked: if (root.docController) root.docController.retry()
                }

                ClarityButton {
                    visible: root.bannerKey === "roomFull"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionRetryNow
                    onClicked: if (root.docController) root.docController.retry()
                }

                ClarityButton {
                    visible: root.bannerKey === "accessChangedWithLocalEdits"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionDiscard
                    onClicked: if (root.docController) root.docController.reloadSaved()
                }

                ClarityButton {
                    visible: root.bannerKey === "documentDeleted" || root.bannerKey === "unavailable"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.inspectorClose
                    onClicked: {
                        root.forceCloseApproved = true
                        root.close()
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // ---- Native Memo Editor Canvas + Toggleable Attached Discussion Drawer ----
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            MemoEditorView {
                id: memoView
                Layout.fillWidth: true
                Layout.fillHeight: true
                docController: root.docController
            }

            SpaceDiscussionDrawer {
                id: memoDiscussionDrawer
                objectName: "memoAttachedDiscussionDrawer"
                visible: root.attachedDiscussionOpen && root.attachedDiscussionRoomId.length > 0
                Layout.preferredWidth: 340
                Layout.fillHeight: true
                drawerTitle: ClarityStrings.spacesDiscussion + " · " + (root.docController ? root.docController.title : ClarityStrings.docKindMemo)
                timelineModel: root.appController ? root.appController.spaceDiscussionTimeline : null
                roomId: root.attachedDiscussionRoomId
                authState: (root.appController && root.appController.authState) ? root.appController.authState : "ready"
                signalOwner: root.appController
                onSendMessage: function(txt) {
                    if (root.appController) root.appController.sendSpaceDiscussionMessage(txt)
                }
                onCloseRequested: function() {
                    root.attachedDiscussionOpen = false
                    if (root.appController) root.appController.closeSpaceDiscussion()
                }
            }
        }
    }

    // Presence Popover (collaborators + Jump to Cursor)
    ClarityCard {
        visible: root.presencePopoverVisible && root.docController && root.docController.collaborators.length > 0
        anchors.top: parent.top
        anchors.topMargin: ClarityTokens.layout_headerHeight + 4
        anchors.right: parent.right
        anchors.rightMargin: ClarityTokens.space_s16
        width: 240
        height: presenceCol.implicitHeight + ClarityTokens.space_s16
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r10
        elevation: 2
        z: 60

        ColumnLayout {
            id: presenceCol
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s8
            spacing: ClarityTokens.space_s4

            Repeater {
                model: root.docController ? root.docController.collaborators : []
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Rectangle {
                        width: 10
                        height: 10
                        radius: 5
                        color: modelData.color || ClarityTokens.accent
                    }

                    Text {
                        Layout.fillWidth: true
                        text: modelData.name || ""
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        elide: Text.ElideRight
                    }

                    ClarityButton {
                        visible: modelData.hasSelection && modelData.head
                        variant: "ghost"
                        implicitHeight: 24
                        text: ClarityStrings.docJumpToCursor
                        onClicked: {
                            root.presencePopoverVisible = false
                            memoView.jumpToOffset(modelData.head.segment, modelData.head.offset)
                        }
                    }
                }
            }
        }
    }

    // Blocking Unsaved Dialog (ONLY when banners 3–6 prevent saving/journaling per spec §1.7)
    ClarityDialog {
        id: unsavedDialog
        width: 420
        title: ClarityStrings.docUnsavedTitle

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s16

            Text {
                Layout.fillWidth: true
                text: ClarityStrings.docUnsavedBody
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Item { Layout.fillWidth: true }

                ClarityButton {
                    variant: "secondary"
                    text: ClarityStrings.docActionKeepOpen
                    onClicked: unsavedDialog.close()
                }

                ClarityButton {
                    variant: "secondary"
                    text: ClarityStrings.docActionExportMine
                    onClicked: {
                        unsavedDialog.close()
                        root.exportMarkdownInteractive()
                    }
                }

                ClarityButton {
                    variant: "danger"
                    text: ClarityStrings.docActionDiscardClose
                    onClicked: {
                        unsavedDialog.close()
                        root.forceCloseApproved = true
                        root.close()
                    }
                }
            }
        }
    }

    // Delete Confirmation Dialog
    ClarityDialog {
        id: deleteConfirmDialog
        width: 400
        title: ClarityStrings.docDelete

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s16

            Text {
                Layout.fillWidth: true
                text: ClarityStrings.format(ClarityStrings.docDeleteConfirm, { title: root.docController ? root.docController.title : "" })
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Item { Layout.fillWidth: true }

                ClarityButton {
                    variant: "secondary"
                    text: ClarityStrings.signinCancel
                    onClicked: deleteConfirmDialog.close()
                }

                ClarityButton {
                    variant: "danger"
                    text: ClarityStrings.docDelete
                    onClicked: {
                        deleteConfirmDialog.close()
                        if (root.docController) root.docController.deleteDocument()
                    }
                }
            }
        }
    }
}
