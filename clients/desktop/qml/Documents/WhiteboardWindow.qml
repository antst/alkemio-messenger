import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity
import Alkemio.Board

// Pop-out Native Read-Only Whiteboard Viewer Window (`WP-COLLAB-2b`):
// - Independent top-level OS Window (survives main window close-to-tray; never embedded in Column 3)
// - 52 px Clarity Header (Whiteboard icon, title, View only pill, Timer badge, Presence + Follow popover,
//   Frames jumper popover, Export PDF / Frame PDF / SVG / Open in Browser / Copy link menu)
// - Native QPainter AKDL v1/v2 canvas with local 60fps pan/zoom & floating Zoom HUD
// - Window-scoped `board` viewer shortcuts (`Qt.WindowShortcut`, zero clash with `app` or `memo` scopes)
Window {
    id: root

    objectName: "whiteboardWindow"
    property var appController: null
    property var docController: null
    property string documentId: ""

    visible: true
    flags: Qt.Window
    modality: Qt.NonModal
    width: 1120
    height: 760
    minimumWidth: 520
    minimumHeight: 400
    color: ClarityTokens.surfaceCanvas
    title: docController ? (docController.title + " — " + ClarityStrings.appName) : ClarityStrings.docKindWhiteboard

    readonly property bool hasFrames: Boolean(docController && docController.frames && docController.frames.length > 0)
    readonly property bool isFollowing: Boolean(docController && docController.followedClientId && docController.followedClientId.length > 0)
    readonly property var activeTimer: (docController && docController.activeTimer) ? docController.activeTimer : ({ active: false })
    readonly property string activeFrameId: {
        if (!hasFrames) return ""
        const idx = (docController.activeFrameIndex >= 0 && docController.activeFrameIndex < docController.frames.length)
                    ? docController.activeFrameIndex : 0
        return docController.frames[idx].frameId || ""
    }

    onActiveChanged: {
        if (active && docController) {
            docController.refreshDocumentInfo()
        }
    }

    onClosing: {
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

    // ---- Window-scoped `board` viewer commands (`Qt.WindowShortcut`, zero clash with `app`/`memo`) ----
    Shortcut { sequences: [ClarityCommands.chord_boardZoomIn, "Ctrl+="]; context: Qt.WindowShortcut; onActivated: boardCanvas.zoomIn() }
    Shortcut { sequence: ClarityCommands.chord_boardZoomOut; context: Qt.WindowShortcut; onActivated: boardCanvas.zoomOut() }
    Shortcut { sequence: ClarityCommands.chord_boardZoomReset; context: Qt.WindowShortcut; onActivated: boardCanvas.resetZoom() }
    Shortcut {
        sequence: ClarityCommands.chord_boardZoomFit
        context: Qt.WindowShortcut
        onActivated: {
            if (root.docController) root.docController.fitScene()
            boardCanvas.fitToScene()
        }
    }
    Shortcut { sequence: ClarityCommands.chord_boardNextFrame; context: Qt.WindowShortcut; onActivated: if (root.docController) root.docController.stepFrame(1) }
    Shortcut { sequence: ClarityCommands.chord_boardPrevFrame; context: Qt.WindowShortcut; onActivated: if (root.docController) root.docController.stepFrame(-1) }
    Shortcut { sequence: ClarityCommands.chord_boardToggleGrid; context: Qt.WindowShortcut; onActivated: boardCanvas.showGrid = !boardCanvas.showGrid }
    Shortcut { sequence: ClarityCommands.chord_boardExportPdf; context: Qt.WindowShortcut; onActivated: root.exportPdfInteractive("") }
    Shortcut { sequence: ClarityCommands.chord_closeWindow; context: Qt.WindowShortcut; onActivated: root.close() }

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

    readonly property string bannerText: {
        if (!docController) return ""
        switch (docController.banner) {
        case "documentDeleted": return ClarityStrings.docBannerDeleted
        case "unavailable": return ClarityStrings.docBannerUnavailable
        case "offline": return ClarityStrings.errorOffline
        case "roomFull": return ClarityStrings.docBannerFull
        default: return ""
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
                spacing: ClarityTokens.space_s12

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

                // View-only status pill
                Rectangle {
                    objectName: "whiteboardViewOnlyPill"
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 26
                    implicitWidth: viewOnlyRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: viewOnlyRow
                        anchors.centerIn: parent
                        spacing: 5

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.docViewOnly
                            size: 13
                            color: ClarityTokens.textSecondary
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.boardViewOnly
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.Medium
                        }
                    }
                }

                // Active Countdown Timer Pill (when a collaborator runs a whiteboard timer)
                Rectangle {
                    objectName: "whiteboardTimerPill"
                    visible: Boolean(root.activeTimer && root.activeTimer.active)
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceSelected
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.accent
                    implicitHeight: 26
                    implicitWidth: timerRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: timerRow
                        anchors.centerIn: parent
                        spacing: 5

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.boardTimer
                            size: 13
                            color: ClarityTokens.accent
                        }

                        Text {
                            objectName: "whiteboardTimerText"
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.activeTimer.formattedText ? root.activeTimer.formattedText : ""
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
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

                // Overflow `⋯` Menu (Export PDF / Frame PDF / SVG / Grid / Open in Browser / Copy link)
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

                        MenuSeparator {}

                        MenuItem {
                            text: ClarityStrings.boardViewGrid
                            checkable: true
                            checked: boardCanvas.showGrid
                            onTriggered: boardCanvas.showGrid = checked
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

        // Inline Status / Recovery Banner (when offline/unavailable/deleted)
        Rectangle {
            visible: root.bannerText.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: 38
            color: ClarityTokens.surfaceRaised

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.statusAlert
                    size: 15
                    color: ClarityTokens.warning
                }

                Text {
                    Layout.fillWidth: true
                    text: root.bannerText
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    elide: Text.ElideRight
                }

                ClarityButton {
                    variant: "secondary"
                    implicitHeight: 26
                    text: ClarityStrings.docActionTryAgain
                    onClicked: if (root.docController) root.docController.retry()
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

        // ---- Main Interactive AKDL v1/v2 Whiteboard Canvas + Floating HUD ----
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            WhiteboardCanvasItem {
                id: boardCanvas
                objectName: "whiteboardCanvas"
                anchors.fill: parent
                docController: root.docController
                darkMode: ClarityTokens.dark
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

            // Floating Clarity Zoom & View HUD (bottom-left)
            Rectangle {
                objectName: "whiteboardZoomHud"
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.bottomMargin: ClarityTokens.space_s16
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceOverlay
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator
                implicitHeight: 36
                implicitWidth: hudRow.implicitWidth + ClarityTokens.space_s8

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
                        onClicked: boardCanvas.showGrid = !boardCanvas.showGrid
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
}
