import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity
import Alkemio.App
import Alkemio.Board

// Pop-out Native Editable Whiteboard Window (`WP-COLLAB-2b` & `WP-COLLAB-3b`, ADR-0014):
// - Independent top-level OS Window (survives main window close-to-tray; never embedded in Column 3)
// - 52 px Clarity Header (Whiteboard icon, title, calm Saved/View-only pill, Reactions, Timer,
//   Presence + Follow popover, Frames popover, Export PDF / Frame PDF / SVG / .excalidraw / Browser)
// - Single floating Tool Palette centered 8 px below header (hidden automatically when read-only)
// - Contextual floating Style Inspector on left (visible ONLY when selection > 0 or drawing tool active)
// - Inline TextEdit overlay synced to scene coordinates + full window-scoped `board` shortcuts
Window {
    id: root

    objectName: "whiteboardWindow"
    property var appController: null
    property var docController: null
    property string documentId: ""
    property bool forceCloseApproved: false
    property bool minimapVisible: false
    property bool findBarVisible: false

    visible: true
    flags: Qt.Window
    modality: Qt.NonModal
    width: 1220
    height: 800
    minimumWidth: 640
    minimumHeight: 460
    color: ClarityTokens.surfaceCanvas
    title: docController ? (docController.title + " — " + ClarityStrings.appName) : ClarityStrings.docKindWhiteboard

    readonly property bool isEditable: Boolean(docController && docController.editable)
    readonly property bool hasFrames: Boolean(docController && docController.frames && docController.frames.length > 0)
    readonly property bool isFollowing: Boolean(docController && docController.followedClientId && docController.followedClientId.length > 0)
    readonly property var activeTimer: (docController && docController.activeTimer) ? docController.activeTimer : ({ active: false })
    readonly property var styleValues: (docController && docController.styleValues) ? docController.styleValues : ({})
    readonly property var styleMixed: (docController && docController.styleMixedFields) ? docController.styleMixedFields : []
    readonly property string activeTool: docController ? docController.activeTool : "select"
    readonly property int selectionCount: docController ? docController.selectionCount : 0
    readonly property bool boardShortcutsEnabled: !inlineTextEdit.activeFocus && !findInput.activeFocus && !(docController && docController.hasTextEdit)
    readonly property bool editShortcutsEnabled: isEditable && boardShortcutsEnabled

    readonly property string activeFrameId: {
        if (!hasFrames) return ""
        const idx = (docController.activeFrameIndex >= 0 && docController.activeFrameIndex < docController.frames.length)
                    ? docController.activeFrameIndex : 0
        return docController.frames[idx].frameId || ""
    }

    property string inlineEditElementId: ""
    property string inlineEditInitialText: ""
    property bool inlineEditCommitting: false

    readonly property string bannerKey: docController ? docController.banner : ""
    readonly property bool bannerIsDanger: bannerKey === "documentDeleted" || bannerKey === "unavailable" ||
                                           bannerKey === "editsNotSaved" || bannerKey === "sizeLimit" ||
                                           bannerKey === "contentRefused" || bannerKey === "accessChangedWithLocalEdits"
    readonly property color swatchOutlineColor: ClarityTokens.dark ? "#9AA3AD" : "#6B7280"

    function isStyleMixed(field) {
        return styleMixed && styleMixed.indexOf(field) >= 0
    }

    function isDrainingUnsaved() {
        return Boolean(docController && docController.phase === "draining" && docController.hasUnsavedEdits &&
                       (docController.saveState === "saving" || docController.saveState === "unconfirmed"))
    }

    function commitOrCancelInlineText() {
        if (!docController || !docController.hasTextEdit || inlineEditCommitting) return
        inlineEditCommitting = true
        const elId = inlineEditElementId || (docController.activeTextEdit ? (docController.activeTextEdit.elementId || "") : "")
        if (elId.length > 0 && inlineTextEdit.text !== inlineEditInitialText) {
            docController.commitTextEdit(elId, inlineTextEdit.text)
        } else {
            docController.cancelTextEdit()
        }
        inlineEditCommitting = false
    }

    readonly property string statusLabel: {
        if (!docController) return ClarityStrings.docStatusConnecting
        if (docController.closingBlocked || bannerKey === "documentDeleted" || bannerKey === "unavailable") {
            return ClarityStrings.docStatusProblem
        }
        if (docController.phase === "connecting") return ClarityStrings.docStatusConnecting
        if (docController.phase === "loading") return ClarityStrings.docStatusLoading
        if (docController.phase === "reconnecting") return ClarityStrings.docStatusReconnecting
        if (docController.phase === "offline") return ClarityStrings.docStatusOffline
        if (docController.viewOnly || bannerKey === "singleEditor" || bannerKey === "noEditPermission") {
            return ClarityStrings.boardViewOnly
        }
        if (docController.saveState === "delayed") return ClarityStrings.docStatusSaveDelayed
        if (isDrainingUnsaved()) return ClarityStrings.docStatusSaving
        return ClarityStrings.docStatusSaved
    }

    readonly property string statusIcon: {
        if (!docController) return ClarityIcons.statusRefresh
        if (docController.closingBlocked || bannerKey === "documentDeleted" || bannerKey === "unavailable") {
            return ClarityIcons.statusAlert
        }
        if (docController.phase === "connecting" || docController.phase === "loading" || docController.phase === "reconnecting") {
            return ClarityIcons.statusRefresh
        }
        if (docController.phase === "offline") return ClarityIcons.docOffline
        if (docController.viewOnly || bannerKey === "singleEditor" || bannerKey === "noEditPermission") {
            return ClarityIcons.docViewOnly
        }
        if (docController.saveState === "delayed") return ClarityIcons.docSaveDelayed
        if (isDrainingUnsaved()) return ClarityIcons.docSaving
        return ClarityIcons.docSaved
    }

    readonly property color statusColor: {
        if (!docController) return ClarityTokens.textSecondary
        if (docController.closingBlocked || bannerKey === "documentDeleted" || bannerKey === "unavailable") {
            return ClarityTokens.danger
        }
        if (docController.phase === "offline" || docController.saveState === "delayed") {
            return ClarityTokens.warning
        }
        return ClarityTokens.textSecondary
    }

    readonly property string bannerText: {
        if (!docController) return ""
        switch (bannerKey) {
        case "documentDeleted": return ClarityStrings.docBannerDeleted
        case "unavailable": return ClarityStrings.docBannerUnavailable
        case "editsNotSaved": return ClarityStrings.docBannerNotSaved
        case "sizeLimit": return ClarityStrings.docBannerSizeLimit
        case "contentRefused": return ClarityStrings.docBannerChangeRefused
        case "accessChangedWithLocalEdits": return ClarityStrings.docBannerAccessChanged
        case "singleEditor": return ClarityStrings.docBannerSingleEditor
        case "noEditPermission": return ClarityStrings.docBannerNoEditAccess
        case "offline": return isEditable ? ClarityStrings.docBannerOffline : ClarityStrings.errorOffline
        case "roomFull": return ClarityStrings.docBannerFull
        case "journalRestored": return ClarityStrings.docBannerRestored
        default: return ""
        }
    }

    onActiveChanged: {
        if (active && docController) {
            docController.refreshDocumentInfo()
        } else if (!active) {
            boardCanvas.setSpacePanActive(false)
            boardCanvas.cancelActivePointer()
        }
    }

    onIsEditableChanged: {
        if (!isEditable && docController && docController.hasTextEdit) {
            docController.cancelTextEdit()
        }
    }

    function openFindBar(initialQuery, navigateToFirst) {
        findBarVisible = true
        if (initialQuery !== undefined && initialQuery !== null && String(initialQuery).length > 0) {
            findInput.text = String(initialQuery)
            if (docController) {
                docController.setFindQuery(String(initialQuery), navigateToFirst !== false)
            }
        }
        findInput.forceActiveFocus()
        if (navigateToFirst !== false) {
            findInput.selectAll()
        }
    }

    function closeFindBar() {
        findBarVisible = false
        if (docController) {
            docController.clearFind()
        }
        canvasStage.forceActiveFocus()
    }

    onClosing: (close) => {
        // Always commit any open inline text draft BEFORE closing or checking closingBlocked
        commitOrCancelInlineText()
        if (!forceCloseApproved && docController && docController.closingBlocked) {
            close.accepted = false
            unsavedBoardDialog.open()
            return
        }
        boardCanvas.cancelActivePointer()
        if (appController && documentId.length > 0) {
            appController.closeDocumentWindow(documentId)
        }
    }

    onMinimapVisibleChanged: {
        if (docController && typeof docController.minimapActive !== "undefined") {
            docController.minimapActive = minimapVisible
        }
    }

    onDocControllerChanged: {
        if (docController && typeof docController.minimapActive !== "undefined") {
            docController.minimapActive = minimapVisible
        }
    }

    Component.onCompleted: {
        if (appController && typeof appController.syncNativeWindowTheme === "function") {
            appController.syncNativeWindowTheme(root)
        }
        if (docController && typeof docController.minimapActive !== "undefined") {
            docController.minimapActive = minimapVisible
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

    Connections {
        target: root.docController
        ignoreUnknownSignals: true
        function onTextEditSessionStarted(elementId, initialText) {
            if (!root.isEditable) return
            root.inlineEditElementId = elementId
            root.inlineEditInitialText = initialText
            inlineTextEdit.text = initialText
            inlineTextEdit.forceActiveFocus()
            inlineTextEdit.selectAll()
        }
        function onTextEditChanged() {
            if (!root.docController || !root.docController.hasTextEdit) {
                root.inlineEditElementId = ""
                root.inlineEditInitialText = ""
            }
        }
    }

    // ---- Window-scoped `board` viewer commands (`Qt.WindowShortcut`) ----
    Shortcut { sequences: [ClarityCommands.chord_boardZoomIn, "Ctrl+="]; context: Qt.WindowShortcut; enabled: root.boardShortcutsEnabled; onActivated: boardCanvas.zoomIn() }
    Shortcut { sequence: ClarityCommands.chord_boardZoomOut; context: Qt.WindowShortcut; enabled: root.boardShortcutsEnabled; onActivated: boardCanvas.zoomOut() }
    Shortcut { sequence: ClarityCommands.chord_boardZoomReset; context: Qt.WindowShortcut; enabled: root.boardShortcutsEnabled; onActivated: boardCanvas.resetZoom() }
    Shortcut {
        sequence: ClarityCommands.chord_boardZoomFit
        context: Qt.WindowShortcut
        enabled: root.boardShortcutsEnabled
        onActivated: {
            if (root.docController) root.docController.fitScene()
            boardCanvas.fitToScene()
        }
    }
    Shortcut {
        sequence: ClarityCommands.chord_boardZoomSelection
        context: Qt.WindowShortcut
        enabled: root.boardShortcutsEnabled && root.selectionCount > 0
        onActivated: if (root.docController) root.docController.fitSelection()
    }
    Shortcut {
        sequence: ClarityCommands.chord_boardFind
        context: Qt.WindowShortcut
        enabled: !inlineTextEdit.activeFocus && !(root.docController && root.docController.hasTextEdit)
        onActivated: root.openFindBar("", true)
    }
    Shortcut { sequence: ClarityCommands.chord_boardNextFrame; context: Qt.WindowShortcut; enabled: root.boardShortcutsEnabled; onActivated: if (root.docController) root.docController.stepFrame(1) }
    Shortcut { sequence: ClarityCommands.chord_boardPrevFrame; context: Qt.WindowShortcut; enabled: root.boardShortcutsEnabled; onActivated: if (root.docController) root.docController.stepFrame(-1) }
    Shortcut {
        sequence: ClarityCommands.chord_boardToggleGrid
        context: Qt.WindowShortcut
        enabled: root.boardShortcutsEnabled
        onActivated: {
            if (root.isEditable && root.docController) root.docController.sendSimpleCommand("toggleGrid")
            else boardCanvas.showGrid = !boardCanvas.showGrid
        }
    }
    Shortcut { sequence: ClarityCommands.chord_boardExportPdf; context: Qt.WindowShortcut; onActivated: root.exportPdfInteractive("") }
    Shortcut { sequence: ClarityCommands.chord_closeWindow; context: Qt.WindowShortcut; onActivated: root.close() }

    // ---- Window-scoped `board` editing commands (disabled when inline TextEdit is focused or view-only) ----
    Shortcut { sequences: ClarityCommands.chord_boardToolSelect.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("select") }
    Shortcut { sequence: ClarityCommands.chord_boardToolHand; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("hand") }
    Shortcut { sequences: ClarityCommands.chord_boardToolRectangle.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("rectangle") }
    Shortcut { sequences: ClarityCommands.chord_boardToolDiamond.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("diamond") }
    Shortcut { sequences: ClarityCommands.chord_boardToolEllipse.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("ellipse") }
    Shortcut { sequences: ClarityCommands.chord_boardToolArrow.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("arrow") }
    Shortcut { sequences: ClarityCommands.chord_boardToolLine.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("line") }
    Shortcut { sequences: ClarityCommands.chord_boardToolDraw.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("draw") }
    Shortcut { sequences: ClarityCommands.chord_boardToolText.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("text") }
    Shortcut { sequence: ClarityCommands.chord_boardToolImage; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.insertImageInteractive() }
    Shortcut { sequence: ClarityCommands.chord_boardToolFrame; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("frame") }
    Shortcut { sequences: ClarityCommands.chord_boardToolEraser.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("eraser") }
    Shortcut { sequence: ClarityCommands.chord_boardToolLaser; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.setTool("laser") }
    Shortcut { sequence: ClarityCommands.chord_boardToolLock; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.toggleToolLocked() }

    Shortcut { sequence: ClarityCommands.chord_boardUndo; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("undo") }
    Shortcut { sequences: ClarityCommands.chord_boardRedo.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("redo") }
    Shortcut { sequence: ClarityCommands.chord_boardGroup; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("groupSelection") }
    Shortcut { sequence: ClarityCommands.chord_boardUngroup; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("ungroupSelection") }
    Shortcut { sequence: ClarityCommands.chord_boardForward; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("bringForward") }
    Shortcut { sequence: ClarityCommands.chord_boardBackward; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("sendBackward") }
    Shortcut { sequence: ClarityCommands.chord_boardToFront; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("bringToFront") }
    Shortcut { sequence: ClarityCommands.chord_boardToBack; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("sendToBack") }
    Shortcut { sequence: ClarityCommands.chord_boardDuplicate; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("duplicateSelection") }
    Shortcut { sequence: ClarityCommands.chord_boardSelectAll; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("selectAll") }
    Shortcut { sequences: ClarityCommands.chord_boardDelete.split("|"); context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled && root.selectionCount > 0; onActivated: root.docController.sendSimpleCommand("deleteSelection") }
    Shortcut { sequence: ClarityCommands.chord_boardToggleSnap; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled; onActivated: root.docController.sendSimpleCommand("toggleSnap") }
    Shortcut { sequence: "Escape"; context: Qt.WindowShortcut; enabled: root.editShortcutsEnabled && root.selectionCount > 0; onActivated: root.docController.sendSimpleCommand("clearSelection") }

    function insertImageInteractive() {
        if (!appController || !docController || !isEditable) return
        const path = appController.promptOpenImageFile()
        if (path && path.length > 0) {
            const center = boardCanvas.viewCenterInScene()
            docController.uploadBoardImageFromFile(path, center.x, center.y)
        }
    }

    function exportPdfInteractive(frameId) {
        if (!appController || !docController) return
        const baseName = (docController.title || "whiteboard").replace(/[^a-zA-Z0-9._-]+/g, "-")
        const safeFrame = (frameId && frameId.length > 0) ? frameId.replace(/[^a-zA-Z0-9._-]+/g, "-") : ""
        const suffix = safeFrame.length > 0 ? ("-" + safeFrame) : ""
        const dest = appController.promptSaveDocumentFile(baseName + suffix + ".pdf", "PDF Document (*.pdf)")
        if (dest && dest.length > 0) {
            docController.exportPdfToFile(dest, frameId || "")
        }
    }

    function exportSvgInteractive(frameId) {
        if (!appController || !docController) return
        const baseName = (docController.title || "whiteboard").replace(/[^a-zA-Z0-9._-]+/g, "-")
        const safeFrame = (frameId && frameId.length > 0) ? frameId.replace(/[^a-zA-Z0-9._-]+/g, "-") : ""
        const suffix = safeFrame.length > 0 ? ("-" + safeFrame) : ""
        const dest = appController.promptSaveDocumentFile(baseName + suffix + ".svg", "SVG Image (*.svg)")
        if (dest && dest.length > 0) {
            docController.exportSvgToFile(dest, frameId || "")
        }
    }

    function exportExcalidrawInteractive() {
        if (!appController || !docController) return
        const baseName = (docController.title || "whiteboard").replace(/[^a-zA-Z0-9._-]+/g, "-")
        const dest = appController.promptSaveDocumentFile(baseName + ".excalidraw", "Excalidraw (*.excalidraw *.json)")
        if (dest && dest.length > 0) {
            docController.exportExcalidrawJsonToFile(dest)
        }
    }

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
                spacing: ClarityTokens.space_s8

                Rectangle {
                    Layout.preferredWidth: 28
                    Layout.preferredHeight: 28
                    radius: ClarityTokens.radius_r6
                    color: ClarityTokens.surfaceSelected

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: ClarityIcons.docWhiteboard
                        size: 16
                        color: ClarityTokens.accent
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Text {
                        objectName: "whiteboardHeaderTitle"
                        Layout.fillWidth: true
                        text: root.docController ? root.docController.title : ClarityStrings.docKindWhiteboard
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                        elide: Text.ElideRight
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.docController ? root.docController.contextLine : ClarityStrings.docKindWhiteboard
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        elide: Text.ElideRight
                    }
                }

                // Calm Status Pill ("Saved" when live writable, "View only" when read-only)
                Rectangle {
                    objectName: "whiteboardStatusPill"
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 26
                    implicitWidth: statusPillRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: statusPillRow
                        anchors.centerIn: parent
                        spacing: 5

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: root.statusIcon
                            size: 13
                            color: root.statusColor
                        }

                        Text {
                            objectName: "whiteboardStatusText"
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.statusLabel
                            color: root.statusColor
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.Medium
                        }
                    }
                }

                // Reactions Popover Button (hidden in view-only mode)
                ClarityButton {
                    objectName: "whiteboardReactionsBtn"
                    visible: root.isEditable
                    variant: "icon"
                    iconSource: ClarityIcons.boardReaction
                    accessibleLabel: ClarityStrings.boardReactions
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.boardReactions
                    onClicked: reactionsPopover.open()

                    Popup {
                        id: reactionsPopover
                        x: Math.max(-140, parent.width - width)
                        y: parent.height + 6
                        padding: ClarityTokens.space_s8

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceOverlay
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                        }

                        contentItem: Row {
                            spacing: ClarityTokens.space_s4
                            Repeater {
                                model: ["👍", "❤️", "🎉", "🔥", "👀", "🙌"]
                                delegate: ClarityButton {
                                    required property string modelData
                                    variant: "ghost"
                                    isEmoji: true
                                    implicitWidth: 34
                                    implicitHeight: 34
                                    text: modelData
                                    onClicked: {
                                        if (root.docController) {
                                            const c = boardCanvas.viewCenterInScene()
                                            root.docController.sendReaction(modelData, c.x, c.y)
                                        }
                                        reactionsPopover.close()
                                    }
                                }
                            }
                        }
                    }
                }

                // Countdown Timer Pill / Popover (hidden in view-only unless an active timer is running; popover gated on isEditable)
                Rectangle {
                    objectName: "whiteboardTimerPill"
                    visible: root.isEditable || Boolean(root.activeTimer && root.activeTimer.active)
                    radius: ClarityTokens.radius_capsule
                    color: (root.activeTimer && root.activeTimer.active) ? ClarityTokens.surfaceSelected : (timerArea.containsMouse ? ClarityTokens.surfaceHover : "transparent")
                    border.width: (root.activeTimer && root.activeTimer.active) ? Clarity.hairline(Screen.devicePixelRatio) : 0
                    border.color: ClarityTokens.accent
                    implicitHeight: 28
                    implicitWidth: (root.activeTimer && root.activeTimer.active) ? (timerRow.implicitWidth + ClarityTokens.space_s16) : 32

                    Row {
                        id: timerRow
                        anchors.centerIn: parent
                        spacing: 5

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.boardTimer
                            size: 14
                            color: (root.activeTimer && root.activeTimer.active) ? ClarityTokens.accent : ClarityTokens.textPrimary
                        }

                        Text {
                            objectName: "whiteboardTimerText"
                            visible: Boolean(root.activeTimer && root.activeTimer.active)
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.activeTimer.formattedText ? root.activeTimer.formattedText : ""
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }
                    }

                    MouseArea {
                        id: timerArea
                        anchors.fill: parent
                        enabled: root.isEditable
                        hoverEnabled: root.isEditable
                        cursorShape: root.isEditable ? Qt.PointingHandCursor : Qt.ArrowCursor
                        Accessible.role: Accessible.Button
                        Accessible.name: ClarityStrings.boardTimer
                        onClicked: if (root.isEditable) timerPopover.open()
                    }

                    Popup {
                        id: timerPopover
                        x: Math.max(-180, parent.width - width)
                        y: parent.height + 6
                        width: 224
                        padding: ClarityTokens.space_s12

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceOverlay
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                        }

                        contentItem: ColumnLayout {
                            spacing: ClarityTokens.space_s8

                            Text {
                                text: ClarityStrings.boardTimer
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_rowTitle
                                font.weight: ClarityTokens.fontWeight_rowTitle
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                Repeater {
                                    model: [
                                        { label: "1m", secs: 60 },
                                        { label: "3m", secs: 180 },
                                        { label: "5m", secs: 300 },
                                        { label: "10m", secs: 600 }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: "secondary"
                                        implicitWidth: 44
                                        implicitHeight: 28
                                        text: modelData.label
                                        onClicked: {
                                            if (root.docController) root.docController.startTimer(modelData.secs)
                                            timerPopover.close()
                                        }
                                    }
                                }
                            }

                            ClarityButton {
                                visible: Boolean(root.activeTimer && root.activeTimer.active)
                                Layout.fillWidth: true
                                variant: "ghost"
                                destructive: true
                                implicitHeight: 28
                                text: ClarityStrings.boardTimerCancel
                                onClicked: {
                                    if (root.docController) root.docController.cancelTimer()
                                    timerPopover.close()
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: ClarityStrings.boardTimerHint
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                }

                // Active Following indicator pill + Stop Following button
                Rectangle {
                    objectName: "whiteboardFollowingPill"
                    visible: root.isFollowing
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceSelected
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.accent
                    implicitHeight: 26
                    implicitWidth: followRow.implicitWidth + ClarityTokens.space_s12

                    Row {
                        id: followRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s4

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.docFollow
                            size: 13
                            color: ClarityTokens.accent
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.format(ClarityStrings.boardFollowing, {
                                name: root.docController ? root.docController.followedUserName : ""
                            })
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }

                        ClarityButton {
                            anchors.verticalCenter: parent.verticalCenter
                            variant: "icon"
                            implicitWidth: 20
                            implicitHeight: 20
                            iconSource: ClarityIcons.actionClose
                            accessibleLabel: ClarityStrings.boardStopFollowing
                            onClicked: if (root.docController) root.docController.stopFollowing()
                        }
                    }
                }

                // Presence collaborator avatar stack button
                Rectangle {
                    id: presenceBtn
                    objectName: "whiteboardPresenceBtn"
                    visible: Boolean(root.docController && root.docController.collaborators && root.docController.collaborators.length > 0)
                    radius: ClarityTokens.radius_capsule
                    color: presenceArea.containsMouse ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 30
                    implicitWidth: presenceStack.implicitWidth + ClarityTokens.space_s12

                    Row {
                        id: presenceStack
                        anchors.centerIn: parent
                        spacing: -4

                        Repeater {
                            model: root.docController ? root.docController.collaborators : []
                            delegate: Rectangle {
                                required property var modelData
                                width: 22
                                height: 22
                                radius: 11
                                color: modelData.color || ClarityTokens.accent
                                border.width: 1.5
                                border.color: ClarityTokens.surfaceCanvas

                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.monogram || "AL"
                                    color: modelData.textColor || "#FFFFFF"
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                }
                            }
                        }
                    }

                    MouseArea {
                        id: presenceArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        Accessible.role: Accessible.Button
                        Accessible.name: ClarityStrings.format(ClarityStrings.docPeopleHere, {
                            count: root.docController ? root.docController.collaborators.length : 0
                        })
                        onClicked: presencePopover.open()
                    }

                    Popup {
                        id: presencePopover
                        x: Math.max(-200, parent.width - width)
                        y: parent.height + 6
                        width: 256
                        padding: ClarityTokens.space_s8

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceOverlay
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                        }

                        contentItem: ColumnLayout {
                            spacing: ClarityTokens.space_s4

                            Text {
                                Layout.fillWidth: true
                                Layout.leftMargin: ClarityTokens.space_s8
                                Layout.topMargin: ClarityTokens.space_s4
                                Layout.bottomMargin: ClarityTokens.space_s4
                                text: ClarityStrings.format(ClarityStrings.docPeopleHere, {
                                    count: root.docController ? root.docController.collaborators.length : 0
                                })
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            Repeater {
                                model: root.docController ? root.docController.collaborators : []
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Rectangle {
                                        Layout.leftMargin: ClarityTokens.space_s4
                                        Layout.preferredWidth: 24
                                        Layout.preferredHeight: 24
                                        radius: 12
                                        color: modelData.color || ClarityTokens.accent

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.monogram || "AL"
                                            color: modelData.textColor || "#FFFFFF"
                                            font.pixelSize: 10
                                            font.weight: Font.DemiBold
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.name || ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                                        elide: Text.ElideRight
                                    }

                                    ClarityButton {
                                        variant: modelData.isFollowed ? "secondary" : "ghost"
                                        implicitHeight: 26
                                        text: modelData.isFollowed
                                              ? ClarityStrings.boardStopFollowing
                                              : ClarityStrings.format(ClarityStrings.boardFollow, { name: modelData.name || "" })
                                        onClicked: {
                                            if (!root.docController) return
                                            if (modelData.isFollowed) {
                                                root.docController.stopFollowing()
                                            } else {
                                                root.docController.followCollaborator(modelData.clientId)
                                            }
                                            presencePopover.close()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Frames jumper popover button
                ClarityButton {
                    id: framesBtn
                    objectName: "whiteboardFramesBtn"
                    variant: "secondary"
                    implicitHeight: 30
                    iconSource: ClarityIcons.boardFrames
                    text: ClarityStrings.boardFrames
                    onClicked: framesPopover.open()

                    Popup {
                        id: framesPopover
                        x: Math.max(-180, parent.width - width)
                        y: parent.height + 6
                        width: 264
                        padding: ClarityTokens.space_s8

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceOverlay
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                        }

                        contentItem: ColumnLayout {
                            spacing: ClarityTokens.space_s4

                            ClarityButton {
                                Layout.fillWidth: true
                                variant: "ghost"
                                alignLeft: true
                                implicitHeight: 30
                                iconSource: ClarityIcons.boardFit
                                text: ClarityStrings.boardZoomFit
                                onClicked: {
                                    if (root.docController) root.docController.fitScene()
                                    boardCanvas.fitToScene()
                                    framesPopover.close()
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                color: ClarityTokens.separator
                            }

                            Text {
                                visible: !root.hasFrames
                                Layout.fillWidth: true
                                Layout.margins: ClarityTokens.space_s8
                                text: ClarityStrings.boardFramesEmpty
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                            }

                            Repeater {
                                model: root.docController ? root.docController.frames : []
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s4

                                    ClarityButton {
                                        Layout.fillWidth: true
                                        variant: "ghost"
                                        alignLeft: true
                                        active: root.docController && root.docController.activeFrameIndex === modelData.index
                                        implicitHeight: 30
                                        text: modelData.name || ""
                                        onClicked: {
                                            if (root.docController) {
                                                root.docController.fitFrame(modelData.frameId)
                                            }
                                            framesPopover.close()
                                        }
                                    }

                                    ClarityButton {
                                        variant: "icon"
                                        implicitWidth: 26
                                        implicitHeight: 26
                                        iconSource: ClarityIcons.docExport
                                        accessibleLabel: ClarityStrings.boardExportFramePdf
                                        ToolTip.visible: hovered
                                        ToolTip.text: ClarityStrings.boardExportFramePdf
                                        onClicked: {
                                            framesPopover.close()
                                            root.exportPdfInteractive(modelData.frameId)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Attached Discussion drawer toggle (ADR-0018: "a discussion never floats alone")
                ClarityButton {
                    objectName: "whiteboardDiscussionToggleBtn"
                    readonly property string discRoomId:
                        (root.appController && typeof root.appController.documentDiscussionRoomId === "function" && root.documentId.length > 0)
                        ? root.appController.documentDiscussionRoomId(root.documentId) : ""
                    visible: discRoomId.length > 0
                    variant: "secondary"
                    implicitHeight: 28
                    active: boardDiscussionDrawer.visible
                    iconSource: ClarityIcons.spacesDiscussion
                    text: ClarityStrings.spacesDiscussion
                    onClicked: {
                        if (!root.appController) return
                        if (boardDiscussionDrawer.drawerOpen) {
                            boardDiscussionDrawer.drawerOpen = false
                            root.appController.closeSpaceDiscussion()
                        } else {
                            boardDiscussionDrawer.drawerOpen = true
                            root.appController.openSpaceDiscussion(
                                discRoomId,
                                root.docController ? root.docController.title : ClarityStrings.spacesDiscussion,
                                "comments")
                        }
                    }
                }

                // Overflow `⋯` Menu
                ClarityButton {
                    id: moreMenuBtn
                    objectName: "whiteboardMoreBtn"
                    variant: "icon"
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    onClicked: moreMenu.popup()

                    Menu {
                        id: moreMenu

                        MenuItem {
                            visible: root.isEditable
                            height: visible ? implicitHeight : 0
                            enabled: Boolean(root.docController && root.docController.canUndo)
                            text: ClarityStrings.docUndo
                            onTriggered: if (root.docController) root.docController.sendSimpleCommand("undo")
                        }

                        MenuItem {
                            visible: root.isEditable
                            height: visible ? implicitHeight : 0
                            enabled: Boolean(root.docController && root.docController.canRedo)
                            text: ClarityStrings.docRedo
                            onTriggered: if (root.docController) root.docController.sendSimpleCommand("redo")
                        }

                        MenuSeparator { visible: root.isEditable; height: visible ? implicitHeight : 0 }

                        MenuItem {
                            objectName: "boardMenuExportPdf"
                            text: ClarityStrings.docExportPdf
                            onTriggered: root.exportPdfInteractive("")
                        }

                        MenuItem {
                            objectName: "boardMenuExportFramePdf"
                            visible: root.hasFrames
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.boardExportFramePdf
                            onTriggered: root.exportPdfInteractive(root.activeFrameId)
                        }

                        MenuItem {
                            objectName: "boardMenuExportSvg"
                            text: ClarityStrings.boardExportSvg
                            onTriggered: root.exportSvgInteractive("")
                        }

                        MenuItem {
                            objectName: "boardMenuExportExcalidraw"
                            text: "Export .excalidraw…"
                            onTriggered: root.exportExcalidrawInteractive()
                        }

                        MenuSeparator {}

                        MenuItem {
                            objectName: "boardMenuFind"
                            text: ClarityStrings.boardFind
                            onTriggered: root.openFindBar("", true)
                        }

                        MenuItem {
                            id: gridMenuItem
                            text: ClarityStrings.boardViewGrid
                            checkable: true
                            checked: boardCanvas.showGrid
                            onTriggered: {
                                if (root.isEditable && root.docController) root.docController.sendSimpleCommand("toggleGrid")
                                else boardCanvas.showGrid = !boardCanvas.showGrid
                                gridMenuItem.checked = Qt.binding(function() { return boardCanvas.showGrid })
                            }
                        }

                        MenuItem {
                            id: snapMenuItem
                            visible: root.isEditable
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.boardViewSnap
                            checkable: true
                            checked: Boolean(root.docController && root.docController.snapEnabled)
                            onTriggered: {
                                if (root.docController) root.docController.sendSimpleCommand("toggleSnap")
                                snapMenuItem.checked = Qt.binding(function() { return Boolean(root.docController && root.docController.snapEnabled) })
                            }
                        }

                        MenuItem {
                            id: minimapMenuItem
                            objectName: "boardMenuMinimap"
                            text: ClarityStrings.boardViewMinimap
                            checkable: true
                            checked: root.minimapVisible
                            onTriggered: {
                                root.minimapVisible = !root.minimapVisible
                                minimapMenuItem.checked = Qt.binding(function() { return root.minimapVisible })
                            }
                        }

                        MenuSeparator {}

                        MenuItem {
                            visible: Boolean(root.docController && root.docController.browserUrl &&
                                             /^https?:\/\//i.test(root.docController.browserUrl))
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.docOpenInBrowser
                            onTriggered: if (root.docController) root.docController.openInBrowser()
                        }

                        MenuItem {
                            visible: Boolean(root.docController && root.docController.browserUrl &&
                                             /^https?:\/\//i.test(root.docController.browserUrl))
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.feedCopyLink
                            onTriggered: if (root.docController) root.docController.copyLinkToClipboard()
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

        // Single Inline Recovery Banner (mirrors DocumentWindow.qml spec §1.6 action matrix)
        Rectangle {
            objectName: "whiteboardRecoveryBanner"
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
                    objectName: "boardBannerExportBtn"
                    visible: root.bannerKey === "documentDeleted" || root.bannerKey === "editsNotSaved" ||
                             root.bannerKey === "sizeLimit" || root.bannerKey === "accessChangedWithLocalEdits"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionExportMine
                    onClicked: root.exportExcalidrawInteractive()
                }

                ClarityButton {
                    objectName: "boardBannerReloadBtn"
                    visible: root.bannerKey === "editsNotSaved" || root.bannerKey === "sizeLimit" ||
                             root.bannerKey === "contentRefused"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionReloadSaved
                    onClicked: if (root.docController) root.docController.reloadSaved()
                }

                ClarityButton {
                    objectName: "boardBannerBrowserBtn"
                    visible: root.bannerKey === "unavailable" &&
                             Boolean(root.docController && root.docController.browserUrl &&
                                     /^https?:\/\//i.test(root.docController.browserUrl))
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docOpenInBrowser
                    onClicked: if (root.docController) root.docController.openInBrowser()
                }

                ClarityButton {
                    objectName: "boardBannerTryAgainBtn"
                    visible: root.bannerKey === "singleEditor"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionTryAgain
                    onClicked: if (root.docController) root.docController.retry()
                }

                ClarityButton {
                    objectName: "boardBannerRetryNowBtn"
                    visible: root.bannerKey === "roomFull"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionRetryNow
                    onClicked: if (root.docController) root.docController.retry()
                }

                ClarityButton {
                    objectName: "boardBannerDiscardBtn"
                    visible: root.bannerKey === "accessChangedWithLocalEdits"
                    variant: "ghost"
                    implicitHeight: 26
                    text: ClarityStrings.docActionDiscard
                    onClicked: if (root.docController) root.docController.reloadSaved()
                }

                ClarityButton {
                    objectName: "boardBannerCloseBtn"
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

        // ---- Main Interactive AKDL v1/v2 Whiteboard Canvas + Floating Palettes ----
        Item {
            id: canvasStage
            Layout.fillWidth: true
            Layout.fillHeight: true
            focus: root.boardShortcutsEnabled

            Keys.onPressed: (ev) => {
                if (ev.key === Qt.Key_Space && !ev.isAutoRepeat && root.boardShortcutsEnabled) {
                    ev.accepted = true
                    boardCanvas.setSpacePanActive(true)
                }
            }
            Keys.onReleased: (ev) => {
                if (ev.key === Qt.Key_Space && !ev.isAutoRepeat) {
                    ev.accepted = true
                    boardCanvas.setSpacePanActive(false)
                }
            }

            WhiteboardCanvasItem {
                id: boardCanvas
                objectName: "whiteboardCanvas"
                anchors.fill: parent
                docController: root.docController
                darkMode: ClarityTokens.dark
                leftInset: styleInspectorCard.visible ? (styleInspectorCard.width + 20) : 0
                topInset: (toolPalette.visible || findBarCard.visible) ? 48 : 0
                bottomInset: minimapCard.visible ? 120 : 0
                onBeforeCanvasPointerDown: root.commitOrCancelInlineText()
            }

            // Attached Discussion Drawer (`ADR-0018`)
            SpaceDiscussionDrawer {
                id: boardDiscussionDrawer
                objectName: "whiteboardAttachedDiscussionDrawer"
                property bool drawerOpen: false
                readonly property string discRoomId:
                    (root.appController && typeof root.appController.documentDiscussionRoomId === "function" && root.documentId.length > 0)
                    ? root.appController.documentDiscussionRoomId(root.documentId) : ""
                visible: drawerOpen && discRoomId.length > 0
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: 340
                z: 45
                drawerTitle: ClarityStrings.spacesDiscussion + " · " + (root.docController ? root.docController.title : ClarityStrings.docKindWhiteboard)
                timelineModel: root.appController ? root.appController.spaceDiscussionTimeline : null
                roomId: discRoomId
                authState: (root.appController && root.appController.authState) ? root.appController.authState : "ready"
                signalOwner: root.appController
                onSendMessage: function(txt) {
                    if (root.appController) root.appController.sendSpaceDiscussionMessage(txt)
                }
                onCloseRequested: function() {
                    drawerOpen = false
                    if (root.appController) root.appController.closeSpaceDiscussion()
                }
            }

            // 0. Floating Find on Canvas Bar (top-right below 52 px header; mirrors Memo Find bar)
            Rectangle {
                id: findBarCard
                objectName: "whiteboardFindBar"
                visible: root.findBarVisible
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s16
                width: 300
                height: 40
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                z: 24

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s8
                    spacing: ClarityTokens.space_s4

                    ClarityIcon {
                        iconUrl: ClarityIcons.actionSearch
                        size: 14
                        color: ClarityTokens.textSecondary
                    }

                    TextField {
                        id: findInput
                        objectName: "whiteboardFindInput"
                        Layout.fillWidth: true
                        placeholderText: ClarityStrings.boardFind
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textTertiary
                        selectionColor: ClarityTokens.accent
                        selectedTextColor: ClarityTokens.textOnAccent
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        background: null
                        onTextEdited: if (root.docController) root.docController.setFindQuery(text, true)
                        Keys.onReturnPressed: (ev) => {
                            if (!root.docController) return
                            if (ev.modifiers & Qt.ShiftModifier) root.docController.findPrev()
                            else root.docController.findNext()
                        }
                        Keys.onEnterPressed: (ev) => {
                            if (!root.docController) return
                            if (ev.modifiers & Qt.ShiftModifier) root.docController.findPrev()
                            else root.docController.findNext()
                        }
                        Keys.onEscapePressed: root.closeFindBar()
                    }

                    Text {
                        objectName: "whiteboardFindCounter"
                        visible: Boolean(root.docController && root.docController.findQuery.length > 0)
                        text: (root.docController && root.docController.findMatchCount > 0)
                              ? ((root.docController.findCurrentIndex + 1) + " / " + root.docController.findMatchCount)
                              : "0 / 0"
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }

                    ClarityButton {
                        objectName: "boardFindPrevBtn"
                        variant: "icon"
                        implicitWidth: 26
                        implicitHeight: 26
                        enabled: Boolean(root.docController && root.docController.findMatchCount > 0)
                        iconSource: ClarityIcons.actionChevronUp
                        accessibleLabel: ClarityStrings.mediaPrevious
                        onClicked: if (root.docController) root.docController.findPrev()
                    }

                    ClarityButton {
                        objectName: "boardFindNextBtn"
                        variant: "icon"
                        implicitWidth: 26
                        implicitHeight: 26
                        enabled: Boolean(root.docController && root.docController.findMatchCount > 0)
                        iconSource: ClarityIcons.actionChevronDown
                        accessibleLabel: ClarityStrings.mediaNext
                        onClicked: if (root.docController) root.docController.findNext()
                    }

                    ClarityButton {
                        objectName: "boardFindCloseBtn"
                        variant: "icon"
                        implicitWidth: 26
                        implicitHeight: 26
                        iconSource: ClarityIcons.actionClose
                        accessibleLabel: ClarityStrings.inspectorClose
                        onClicked: root.closeFindBar()
                    }
                }
            }

            // 1. Single Floating Tool Palette (centered 8 px below 52 px header; hidden when view-only)
            Rectangle {
                id: toolPalette
                objectName: "whiteboardToolPalette"
                visible: root.isEditable
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: ClarityTokens.space_s8
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                implicitHeight: 40
                implicitWidth: toolRow.implicitWidth + ClarityTokens.space_s12
                z: 20

                Row {
                    id: toolRow
                    anchors.centerIn: parent
                    spacing: 2

                    Repeater {
                        model: [
                            { id: "select", icon: ClarityIcons.boardSelect, label: ClarityStrings.boardToolSelect },
                            { id: "hand", icon: ClarityIcons.boardHand, label: ClarityStrings.boardToolHand },
                            { id: "rectangle", icon: ClarityIcons.boardRectangle, label: ClarityStrings.boardToolRectangle },
                            { id: "diamond", icon: ClarityIcons.boardDiamond, label: ClarityStrings.boardToolDiamond },
                            { id: "ellipse", icon: ClarityIcons.boardEllipse, label: ClarityStrings.boardToolEllipse },
                            { id: "arrow", icon: ClarityIcons.boardArrow, label: ClarityStrings.boardToolArrow },
                            { id: "line", icon: ClarityIcons.boardLine, label: ClarityStrings.boardToolLine },
                            { id: "draw", icon: ClarityIcons.boardDraw, label: ClarityStrings.boardToolDraw },
                            { id: "text", icon: ClarityIcons.boardText, label: ClarityStrings.boardToolText },
                            { id: "image", icon: ClarityIcons.boardImage, label: ClarityStrings.boardToolImage },
                            { id: "frame", icon: ClarityIcons.boardFrame, label: ClarityStrings.boardToolFrame },
                            { id: "eraser", icon: ClarityIcons.boardEraser, label: ClarityStrings.boardToolEraser },
                            { id: "laser", icon: ClarityIcons.boardLaser, label: ClarityStrings.boardToolLaser }
                        ]
                        delegate: ClarityButton {
                            required property var modelData
                            objectName: "boardToolBtn_" + modelData.id
                            variant: "icon"
                            implicitWidth: 30
                            implicitHeight: 30
                            active: modelData.id !== "image" && root.activeTool === modelData.id
                            iconSource: modelData.icon
                            accessibleLabel: modelData.label
                            ToolTip.visible: hovered
                            ToolTip.text: modelData.label
                            onClicked: {
                                if (!root.docController) return
                                if (modelData.id === "image") {
                                    root.insertImageInteractive()
                                } else {
                                    root.docController.setTool(modelData.id)
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Clarity.hairline(Screen.devicePixelRatio)
                        height: 20
                        color: ClarityTokens.separator
                    }

                    ClarityButton {
                        objectName: "boardToolLockBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        active: Boolean(root.docController && root.docController.toolLocked)
                        iconSource: ClarityIcons.boardLock
                        accessibleLabel: ClarityStrings.boardToolLock
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardToolLock
                        onClicked: if (root.docController) root.docController.toggleToolLocked()
                    }

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Clarity.hairline(Screen.devicePixelRatio)
                        height: 20
                        color: ClarityTokens.separator
                    }

                    ClarityButton {
                        objectName: "boardUndoBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        enabled: Boolean(root.docController && root.docController.canUndo)
                        iconSource: ClarityIcons.memoUndo
                        accessibleLabel: ClarityStrings.docUndo
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.docUndo
                        onClicked: if (root.docController) root.docController.sendSimpleCommand("undo")
                    }

                    ClarityButton {
                        objectName: "boardRedoBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        enabled: Boolean(root.docController && root.docController.canRedo)
                        iconSource: ClarityIcons.memoRedo
                        accessibleLabel: ClarityStrings.docRedo
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.docRedo
                        onClicked: if (root.docController) root.docController.sendSimpleCommand("redo")
                    }
                }
            }

            // 2. Contextual Floating Style Inspector (left card, visible ONLY when selection > 0 or drawing tool active)
            Rectangle {
                id: styleInspectorCard
                objectName: "whiteboardStyleInspector"
                visible: Boolean(root.docController && root.docController.showStyleInspector)
                anchors.left: parent.left
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.top: parent.top
                anchors.topMargin: 58
                width: 224
                height: Math.min(styleScrollCol.implicitHeight + ClarityTokens.space_s24, parent.height - 128)
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                z: 18

                Flickable {
                    anchors.fill: parent
                    anchors.margins: ClarityTokens.space_s12
                    clip: true
                    contentWidth: width
                    contentHeight: styleScrollCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: styleScrollCol
                        width: parent.width
                        spacing: ClarityTokens.space_s8

                        // Stroke Color
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: ClarityStrings.boardStyleStroke
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    objectName: "boardStyleMixedStroke"
                                    visible: root.isStyleMixed("strokeColor")
                                    text: ClarityStrings.boardStyleMixed
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }

                            Row {
                                spacing: 3
                                Repeater {
                                    model: ["#1A1D21", "#0B7285", "#2B6CB0", "#1F9D55", "#C77700", "#D92D20", "#7A4DD8"]
                                    delegate: Item {
                                        required property string modelData
                                        readonly property bool isSelected: !root.isStyleMixed("strokeColor") && root.styleValues.strokeColor === modelData
                                        width: 26; height: 26

                                        // Color-independent outer selection ring (textPrimary + 2 px panel gap)
                                        Rectangle {
                                            visible: parent.isSelected
                                            anchors.fill: parent
                                            radius: 8
                                            color: "transparent"
                                            border.width: 2
                                            border.color: ClarityTokens.textPrimary
                                        }

                                        Rectangle {
                                            anchors.centerIn: parent
                                            width: parent.isSelected ? 18 : 22
                                            height: parent.isSelected ? 18 : 22
                                            radius: parent.isSelected ? 5 : 6
                                            color: modelData
                                            border.width: parent.isSelected ? 0 : 1.25
                                            border.color: root.swatchOutlineColor
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ strokeColor: modelData })
                                        }
                                    }
                                }
                            }
                        }

                        // Fill Color
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: ClarityStrings.boardStyleFill
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    objectName: "boardStyleMixedFill"
                                    visible: root.isStyleMixed("backgroundColor")
                                    text: ClarityStrings.boardStyleMixed
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }

                            Row {
                                spacing: 3
                                Repeater {
                                    model: ["transparent", "#E6F7FA", "#E8F7EE", "#FFF8E8", "#FDF2F2", "#F3EEFF", "#F1F3F6"]
                                    delegate: Item {
                                        required property string modelData
                                        readonly property bool isSelected: !root.isStyleMixed("backgroundColor") && root.styleValues.backgroundColor === modelData
                                        width: 26; height: 26

                                        Rectangle {
                                            visible: parent.isSelected
                                            anchors.fill: parent
                                            radius: 8
                                            color: "transparent"
                                            border.width: 2
                                            border.color: ClarityTokens.textPrimary
                                        }

                                        Rectangle {
                                            anchors.centerIn: parent
                                            width: parent.isSelected ? 18 : 22
                                            height: parent.isSelected ? 18 : 22
                                            radius: parent.isSelected ? 5 : 6
                                            color: modelData === "transparent" ? ClarityTokens.surfaceCanvas : modelData
                                            border.width: parent.isSelected ? 0 : 1.25
                                            border.color: root.swatchOutlineColor

                                            Rectangle {
                                                visible: modelData === "transparent"
                                                anchors.centerIn: parent
                                                width: parent.width - 6; height: 1.5
                                                rotation: -45
                                                color: ClarityTokens.danger
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ backgroundColor: modelData })
                                        }
                                    }
                                }
                            }
                        }

                        // Fill Pattern (Solid | Hachure | Cross-hatch | Zigzag)
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: ClarityStrings.boardStyleFill + " style"
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    visible: root.isStyleMixed("fillStyle")
                                    text: ClarityStrings.boardStyleMixed
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { id: "solid", label: "Solid" },
                                        { id: "hachure", label: "Hatch" },
                                        { id: "crossHatch", label: "Cross" },
                                        { id: "zigzag", label: "Zig" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("fillStyle") && root.styleValues.fillStyle === modelData.id) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("fillStyle") && root.styleValues.fillStyle === modelData.id
                                        implicitWidth: 42
                                        implicitHeight: 26
                                        text: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ fillStyle: modelData.id })
                                    }
                                }
                            }
                        }

                        // Stroke Width & Stroke Style
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4
                                Text {
                                    text: ClarityStrings.boardStyleWidth
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Row {
                                    spacing: 4
                                    Repeater {
                                        model: [1, 2, 4]
                                        delegate: ClarityButton {
                                            required property int modelData
                                            variant: (!root.isStyleMixed("strokeWidth") && Math.round(root.styleValues.strokeWidth || 2) === modelData) ? "secondary" : "ghost"
                                            active: !root.isStyleMixed("strokeWidth") && Math.round(root.styleValues.strokeWidth || 2) === modelData
                                            implicitWidth: 28
                                            implicitHeight: 26
                                            text: String(modelData)
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ strokeWidth: modelData })
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4
                                Text {
                                    text: ClarityStrings.boardStyleDash
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Row {
                                    spacing: 4
                                    Repeater {
                                        model: [
                                            { id: "solid", label: "—" },
                                            { id: "dashed", label: "- -" },
                                            { id: "dotted", label: "···" }
                                        ]
                                        delegate: ClarityButton {
                                            required property var modelData
                                            variant: (!root.isStyleMixed("strokeStyle") && root.styleValues.strokeStyle === modelData.id) ? "secondary" : "ghost"
                                            active: !root.isStyleMixed("strokeStyle") && root.styleValues.strokeStyle === modelData.id
                                            implicitWidth: 30
                                            implicitHeight: 26
                                            text: modelData.label
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ strokeStyle: modelData.id })
                                        }
                                    }
                                }
                            }
                        }

                        // Sloppiness (Roughness) & Corners (Roundness)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4
                                Text {
                                    text: ClarityStrings.boardStyleSloppiness
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Row {
                                    spacing: 4
                                    Repeater {
                                        model: [0, 1, 2]
                                        delegate: ClarityButton {
                                            required property int modelData
                                            variant: (!root.isStyleMixed("roughness") && Math.round(root.styleValues.roughness || 0) === modelData) ? "secondary" : "ghost"
                                            active: !root.isStyleMixed("roughness") && Math.round(root.styleValues.roughness || 0) === modelData
                                            implicitWidth: 28
                                            implicitHeight: 26
                                            text: String(modelData)
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ roughness: modelData })
                                        }
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4
                                Text {
                                    text: ClarityStrings.boardStyleCorners
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Row {
                                    spacing: 4
                                    Repeater {
                                        model: [
                                            { val: false, label: "□" },
                                            { val: true, label: "▢" }
                                        ]
                                        delegate: ClarityButton {
                                            required property var modelData
                                            variant: (!root.isStyleMixed("rounded") && Boolean(root.styleValues.rounded) === modelData.val) ? "secondary" : "ghost"
                                            active: !root.isStyleMixed("rounded") && Boolean(root.styleValues.rounded) === modelData.val
                                            implicitWidth: 34
                                            implicitHeight: 26
                                            text: modelData.label
                                            onClicked: if (root.docController) root.docController.applyStylePatch({ rounded: modelData.val })
                                        }
                                    }
                                }
                            }
                        }

                        // Opacity (Rust domain scale 0..100)
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: ClarityStrings.boardStyleOpacity
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    objectName: "boardStyleOpacityValue"
                                    text: root.isStyleMixed("opacity")
                                          ? ClarityStrings.boardStyleMixed
                                          : (Math.round(root.styleValues.opacity !== undefined ? root.styleValues.opacity : 100) + "%")
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [25, 50, 75, 100]
                                    delegate: ClarityButton {
                                        required property int modelData
                                        readonly property real currentOp: root.styleValues.opacity !== undefined ? root.styleValues.opacity : 100
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("opacity") && Math.abs(currentOp - modelData) < 5) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("opacity") && Math.abs(currentOp - modelData) < 5
                                        implicitWidth: 40
                                        implicitHeight: 26
                                        text: modelData + "%"
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ opacity: modelData })
                                    }
                                }
                            }
                        }

                        // Arrow Type & Arrowheads (shown when arrow tool active or selection present)
                        ColumnLayout {
                            visible: root.activeTool === "arrow" || root.selectionCount > 0
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            Text {
                                text: ClarityStrings.boardStyleArrowType
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { id: "straight", icon: ClarityIcons.boardArrowStraight, label: "Straight" },
                                        { id: "curved", icon: ClarityIcons.boardArrowCurved, label: "Curved" },
                                        { id: "elbow", icon: ClarityIcons.boardArrowElbow, label: "Elbow" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("arrowType") && root.styleValues.arrowType === modelData.id) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("arrowType") && root.styleValues.arrowType === modelData.id
                                        implicitWidth: 40
                                        implicitHeight: 28
                                        iconSource: modelData.icon
                                        accessibleLabel: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ arrowType: modelData.id })
                                    }
                                }
                            }

                            Text {
                                text: ClarityStrings.boardStyleArrowheads
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { id: "none", label: "—" },
                                        { id: "arrow", label: "→" },
                                        { id: "triangle", label: "▸" },
                                        { id: "dot", label: "•" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("endArrowhead") && root.styleValues.endArrowhead === modelData.id) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("endArrowhead") && root.styleValues.endArrowhead === modelData.id
                                        implicitWidth: 38
                                        implicitHeight: 26
                                        text: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ endArrowhead: modelData.id })
                                    }
                                }
                            }
                        }

                        // Text Size, Font & Align (shown when text tool active or selection present)
                        ColumnLayout {
                            visible: root.activeTool === "text" || root.selectionCount > 0
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: ClarityStrings.boardStyleTextSize
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    visible: root.isStyleMixed("fontSize") || root.isStyleMixed("fontFamily") || root.isStyleMixed("textAlign")
                                    text: ClarityStrings.boardStyleMixed
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { val: 16, label: "S" },
                                        { val: 20, label: "M" },
                                        { val: 28, label: "L" },
                                        { val: 36, label: "XL" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("fontSize") && Math.round(root.styleValues.fontSize || 20) === modelData.val) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("fontSize") && Math.round(root.styleValues.fontSize || 20) === modelData.val
                                        implicitWidth: 38
                                        implicitHeight: 26
                                        text: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ fontSize: modelData.val })
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { id: "left", label: "Left" },
                                        { id: "center", label: "Center" },
                                        { id: "right", label: "Right" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("textAlign") && root.styleValues.textAlign === modelData.id) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("textAlign") && root.styleValues.textAlign === modelData.id
                                        implicitWidth: 52
                                        implicitHeight: 24
                                        text: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ textAlign: modelData.id })
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: [
                                        { id: 1, label: "Hand" },
                                        { id: 2, label: "Sans" },
                                        { id: 3, label: "Mono" }
                                    ]
                                    delegate: ClarityButton {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        variant: (!root.isStyleMixed("fontFamily") && Math.round(root.styleValues.fontFamily || 2) === modelData.id) ? "secondary" : "ghost"
                                        active: !root.isStyleMixed("fontFamily") && Math.round(root.styleValues.fontFamily || 2) === modelData.id
                                        implicitWidth: 52
                                        implicitHeight: 24
                                        text: modelData.label
                                        onClicked: if (root.docController) root.docController.applyStylePatch({ fontFamily: modelData.id })
                                    }
                                }
                            }
                        }

                        // Authoritative Image Crop (visible ONLY when Rust BoardUiState reports selectedImageId)
                        ColumnLayout {
                            objectName: "boardStyleImageCropSection"
                            visible: Boolean(root.isEditable && root.docController &&
                                             root.docController.selectedImageId &&
                                             root.docController.selectedImageId.length > 0)
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            Text {
                                text: ClarityStrings.boardToolImage
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4

                                ClarityButton {
                                    objectName: "boardCropImageBtn"
                                    Layout.fillWidth: true
                                    variant: "secondary"
                                    implicitWidth: 68
                                    implicitHeight: 26
                                    text: "Crop"
                                    onClicked: if (root.docController) root.docController.cropSelectedImage()
                                }

                                ClarityButton {
                                    objectName: "boardResetCropBtn"
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    enabled: Boolean(root.docController && root.docController.selectedImageHasCrop)
                                    implicitWidth: 78
                                    implicitHeight: 26
                                    text: "Reset Crop"
                                    onClicked: if (root.docController) root.docController.resetSelectedImageCrop()
                                }
                            }
                        }

                        // Authoritative Elbow Segments (visible ONLY when Rust BoardUiState reports selectedElbowId + interior segments)
                        ColumnLayout {
                            objectName: "boardStyleElbowSection"
                            visible: Boolean(root.isEditable && root.docController &&
                                             root.docController.selectedElbowId &&
                                             root.docController.selectedElbowId.length > 0 &&
                                             root.docController.selectedElbowInteriorSegments &&
                                             root.docController.selectedElbowInteriorSegments.length > 0)
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            Text {
                                text: "Elbow Segments"
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4

                                ClarityButton {
                                    objectName: "boardPinMidSegmentBtn"
                                    Layout.fillWidth: true
                                    variant: "secondary"
                                    implicitWidth: 68
                                    implicitHeight: 26
                                    text: "Pin Mid"
                                    onClicked: if (root.docController) root.docController.pinMiddleElbowSegment()
                                }

                                ClarityButton {
                                    objectName: "boardResetPinsBtn"
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    enabled: Boolean(root.docController &&
                                                     root.docController.selectedElbowPinnedSegments &&
                                                     root.docController.selectedElbowPinnedSegments.length > 0)
                                    implicitWidth: 78
                                    implicitHeight: 26
                                    text: "Reset Pins"
                                    onClicked: if (root.docController) root.docController.resetAllElbowPins()
                                }
                            }
                        }

                        // Selection Actions (Arrange / Group / Lock / Duplicate / Delete)
                        ColumnLayout {
                            visible: root.selectionCount > 0
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                color: ClarityTokens.separator
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: ClarityIcons.boardFront
                                    accessibleLabel: ClarityStrings.boardArrangeFront
                                    ToolTip.visible: hovered; ToolTip.text: ClarityStrings.boardArrangeFront
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand("bringToFront")
                                }
                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: ClarityIcons.boardBack
                                    accessibleLabel: ClarityStrings.boardArrangeBack
                                    ToolTip.visible: hovered; ToolTip.text: ClarityStrings.boardArrangeBack
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand("sendToBack")
                                }
                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: (root.docController && root.docController.selectionGrouped) ? ClarityIcons.boardUngroup : ClarityIcons.boardGroup
                                    accessibleLabel: (root.docController && root.docController.selectionGrouped) ? ClarityStrings.boardUngroup : ClarityStrings.boardGroup
                                    ToolTip.visible: hovered
                                    ToolTip.text: accessibleLabel
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand(
                                        root.docController.selectionGrouped ? "ungroupSelection" : "groupSelection")
                                }
                                ClarityButton {
                                    objectName: "boardActionLockBtn"
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    active: Boolean(root.docController && root.docController.selectionLocked)
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: ClarityIcons.boardLock
                                    accessibleLabel: ClarityStrings.boardLock
                                    ToolTip.visible: hovered; ToolTip.text: ClarityStrings.boardLock
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand("toggleLockSelection")
                                }
                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: ClarityIcons.boardDuplicate
                                    accessibleLabel: ClarityStrings.boardDuplicate
                                    ToolTip.visible: hovered; ToolTip.text: ClarityStrings.boardDuplicate
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand("duplicateSelection")
                                }
                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    destructive: true
                                    implicitWidth: 28; implicitHeight: 28
                                    iconSource: ClarityIcons.boardDelete
                                    accessibleLabel: ClarityStrings.boardDelete
                                    ToolTip.visible: hovered; ToolTip.text: ClarityStrings.boardDelete
                                    onClicked: if (root.docController) root.docController.sendSimpleCommand("deleteSelection")
                                }
                            }
                        }
                    }
                }
            }

            // 3. Inline TextEdit Overlay positioned reactively to camera pan/zoom & element angle
            Rectangle {
                id: inlineTextOverlay
                objectName: "whiteboardInlineTextOverlay"
                visible: Boolean(root.isEditable && root.docController && root.docController.hasTextEdit)
                readonly property var te: (root.docController && root.docController.activeTextEdit) ? root.docController.activeTextEdit : ({})
                x: (te.x || 0) * boardCanvas.zoom + boardCanvas.offsetX
                y: (te.y || 0) * boardCanvas.zoom + boardCanvas.offsetY
                width: Math.max(120, (te.width || 160) * boardCanvas.zoom)
                height: Math.max(36, (te.height || 40) * boardCanvas.zoom)
                rotation: (te.angle || 0) * 180.0 / Math.PI
                transformOrigin: Item.Center
                radius: ClarityTokens.radius_r4
                color: Qt.rgba(1, 1, 1, 0.94)
                border.width: 2
                border.color: ClarityTokens.accent
                z: 25

                TextEdit {
                    id: inlineTextEdit
                    objectName: "whiteboardInlineTextEdit"
                    anchors.fill: parent
                    anchors.margins: 6
                    color: "#1A1D21"
                    font.pixelSize: Math.max(12, Math.round((inlineTextOverlay.te.fontSize || 16) * boardCanvas.zoom))
                    wrapMode: TextEdit.Wrap
                    selectByMouse: true

                    onActiveFocusChanged: {
                        if (!activeFocus && root.isEditable && root.docController && root.docController.hasTextEdit) {
                            root.commitOrCancelInlineText()
                        }
                    }

                    Keys.onPressed: (ev) => {
                        if (ev.key === Qt.Key_Escape) {
                            ev.accepted = true
                            if (root.docController) root.docController.cancelTextEdit()
                        } else if ((ev.key === Qt.Key_Return || ev.key === Qt.Key_Enter) &&
                                   (ev.modifiers & Qt.ControlModifier)) {
                            ev.accepted = true
                            const elId = root.inlineEditElementId || inlineTextOverlay.te.elementId || ""
                            if (root.docController && elId.length > 0) {
                                root.inlineEditCommitting = true
                                root.docController.commitTextEdit(elId, inlineTextEdit.text)
                                root.inlineEditCommitting = false
                            }
                        }
                    }
                }
            }

            // Floating "Scroll back to content" pill when panned away from scene bounds
            ClarityButton {
                objectName: "whiteboardScrollToContentBtn"
                visible: boardCanvas.contentOffscreen
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: ClarityTokens.space_s20
                variant: "secondary"
                implicitHeight: 34
                iconSource: ClarityIcons.boardFit
                text: ClarityStrings.boardScrollToContent
                onClicked: {
                    if (root.docController) root.docController.fitScene()
                    boardCanvas.fitToScene()
                }
            }

            // Toggleable Minimap Card (bottom-right above Zoom HUD; click/drag pans local camera)
            Rectangle {
                id: minimapCard
                objectName: "whiteboardMinimapCard"
                visible: root.minimapVisible
                anchors.right: parent.right
                anchors.bottom: zoomHud.top
                anchors.rightMargin: ClarityTokens.space_s16
                anchors.bottomMargin: ClarityTokens.space_s8
                width: 196
                height: 112
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: 1.5
                border.color: ClarityTokens.dark ? "#94A3B8" : "#64748B"
                clip: true
                z: 20

                WhiteboardMinimapItem {
                    id: minimapView
                    objectName: "whiteboardMinimap"
                    anchors.fill: parent
                    anchors.margins: 4
                    docController: root.docController
                    darkMode: ClarityTokens.dark
                    canvasOffsetX: boardCanvas.offsetX
                    canvasOffsetY: boardCanvas.offsetY
                    canvasZoom: boardCanvas.zoom
                    canvasWidth: boardCanvas.width
                    canvasHeight: boardCanvas.height
                    onNavigateToScenePoint: (sx, sy) => boardCanvas.centerOnScenePoint(sx, sy)
                }
            }

            // Floating Clarity Zoom & View HUD (bottom-right, matching Apple & Android)
            Rectangle {
                id: zoomHud
                objectName: "whiteboardZoomHud"
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: ClarityTokens.space_s16
                anchors.bottomMargin: ClarityTokens.space_s16
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                implicitHeight: 36
                implicitWidth: hudRow.implicitWidth + ClarityTokens.space_s8
                z: 20

                Row {
                    id: hudRow
                    anchors.centerIn: parent
                    spacing: 2

                    ClarityButton {
                        objectName: "boardHudZoomOutBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.actionMinus
                        accessibleLabel: ClarityStrings.boardZoomOut
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardZoomOut
                        onClicked: boardCanvas.zoomOut()
                    }

                    ClarityButton {
                        objectName: "boardHudZoomResetBtn"
                        variant: "ghost"
                        implicitHeight: 30
                        implicitWidth: 54
                        text: Math.round(boardCanvas.zoom * 100) + "%"
                        accessibleLabel: ClarityStrings.boardZoomReset
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardZoomReset
                        onClicked: boardCanvas.resetZoom()
                    }

                    ClarityButton {
                        objectName: "boardHudZoomInBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.actionPlus
                        accessibleLabel: ClarityStrings.boardZoomIn
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardZoomIn
                        onClicked: boardCanvas.zoomIn()
                    }

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Clarity.hairline(Screen.devicePixelRatio)
                        height: 18
                        color: ClarityTokens.separator
                    }

                    ClarityButton {
                        objectName: "boardHudFitBtn"
                        variant: "icon"
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.boardFit
                        accessibleLabel: ClarityStrings.boardZoomFit
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardZoomFit
                        onClicked: {
                            if (root.docController) root.docController.fitScene()
                            boardCanvas.fitToScene()
                        }
                    }

                    ClarityButton {
                        objectName: "boardHudGridBtn"
                        variant: "icon"
                        active: boardCanvas.showGrid
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.boardGrid
                        accessibleLabel: ClarityStrings.boardViewGrid
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardViewGrid
                        onClicked: {
                            if (root.isEditable && root.docController) root.docController.sendSimpleCommand("toggleGrid")
                            else boardCanvas.showGrid = !boardCanvas.showGrid
                        }
                    }

                    ClarityButton {
                        objectName: "boardHudSnapBtn"
                        visible: root.isEditable
                        variant: "icon"
                        active: Boolean(root.docController && root.docController.snapEnabled)
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.boardSnap
                        accessibleLabel: ClarityStrings.boardViewSnap
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardViewSnap
                        onClicked: if (root.docController) root.docController.sendSimpleCommand("toggleSnap")
                    }

                    ClarityButton {
                        objectName: "boardHudMinimapBtn"
                        variant: "icon"
                        active: root.minimapVisible
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.boardMinimap
                        accessibleLabel: ClarityStrings.boardViewMinimap
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.boardViewMinimap
                        onClicked: root.minimapVisible = !root.minimapVisible
                    }
                }
            }

            // Subtle in-window status toast
            Rectangle {
                visible: Boolean(root.docController && root.docController.statusToast.length > 0)
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: ClarityTokens.space_s20
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                implicitHeight: 34
                implicitWidth: toastTxt.implicitWidth + ClarityTokens.space_s24
                z: 30

                Text {
                    id: toastTxt
                    anchors.centerIn: parent
                    text: root.docController ? root.docController.statusToast : ""
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                }
            }
        }
    }

    // Unsaved-close confirmation ONLY on unsaveable error banners (matches DocumentWindow.qml)
    ClarityDialog {
        id: unsavedBoardDialog
        objectName: "whiteboardUnsavedDialog"
        width: 440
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
                    onClicked: unsavedBoardDialog.close()
                }

                ClarityButton {
                    objectName: "unsavedBoardExportBtn"
                    variant: "secondary"
                    text: ClarityStrings.docActionExportMine
                    onClicked: {
                        unsavedBoardDialog.close()
                        root.exportExcalidrawInteractive()
                    }
                }

                ClarityButton {
                    objectName: "unsavedBoardDiscardBtn"
                    variant: "danger"
                    text: ClarityStrings.docActionDiscardClose
                    onClicked: {
                        unsavedBoardDialog.close()
                        if (root.docController) root.docController.discardLocalEdits()
                        root.forceCloseApproved = true
                        root.close()
                    }
                }
            }
        }
    }
}
