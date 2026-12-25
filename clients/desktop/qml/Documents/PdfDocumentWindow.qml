import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Alkemio.Clarity
import Alkemio.App

// WP-M7-1c Native In-App PDF Pop-Out Window (zero web-client fallback for PDFs).
// Renders cached PDF pages natively via `image://alkemio-pdf/...` (`Qt6::Pdf` / Poppler)
// alongside an independent attached `SpaceDiscussionDrawer` bound to Rust `RoomInterest` slot `"pdf:<docId>"`.
ApplicationWindow {
    id: win
    objectName: "pdfDocumentWindow"

    property var appController: null
    property var docController: null
    property string documentId: ""

    readonly property bool isLoading: Boolean(docController && docController.loading)
    readonly property string errorText: (docController && docController.errorText) ? String(docController.errorText) : ""
    readonly property int pageCount: (docController && docController.pageCount) ? Number(docController.pageCount) : 0
    readonly property int currentPage: (docController && docController.currentPage) ? Number(docController.currentPage) : 1
    readonly property real zoomFactor: (docController && docController.zoomFactor) ? Number(docController.zoomFactor) : 1.0
    readonly property int zoomPercent: Math.round(zoomFactor * 100)
    readonly property int renderRevision: (docController && docController.renderRevision) ? Number(docController.renderRevision) : 0
    readonly property bool hasWebUrl: Boolean(docController && docController.hasWebUrl)
    readonly property bool hasLocalFile: Boolean(docController && docController.localPath && String(docController.localPath).length > 0)
    readonly property bool hasDiscussion: Boolean(docController && docController.hasDiscussion)
    readonly property bool discussionVisible: Boolean(docController && docController.discussionVisible)
    readonly property var discussionCtrl: (docController && docController.discussion) ? docController.discussion : null

    width: 1180
    height: 820
    minimumWidth: 760
    minimumHeight: 540
    title: (docController && docController.title && docController.title.length > 0)
           ? docController.title
           : ClarityStrings.pdfKindLabel
    color: ClarityTokens.surfaceCanvas

    onClosing: (close) => {
        if (docController && typeof docController.closeSession === "function") {
            docController.closeSession()
        }
        if (appController && documentId.length > 0 && typeof appController.closeDocumentWindow === "function") {
            appController.closeDocumentWindow(documentId)
        }
        close.accepted = true
    }

    Connections {
        target: win.appController
        ignoreUnknownSignals: true
        function onAppearanceChanged() {
            if (win.appController && typeof win.appController.syncNativeWindowTheme === "function") {
                win.appController.syncNativeWindowTheme(win)
            }
        }
    }

    Component.onCompleted: {
        if (win.appController && typeof win.appController.syncNativeWindowTheme === "function") {
            win.appController.syncNativeWindowTheme(win)
        }
    }

    Shortcut {
        sequence: StandardKey.ZoomIn
        context: Qt.WindowShortcut
        onActivated: if (win.docController) win.docController.zoomIn()
    }
    Shortcut {
        sequence: StandardKey.ZoomOut
        context: Qt.WindowShortcut
        onActivated: if (win.docController) win.docController.zoomOut()
    }
    Shortcut {
        sequence: "Ctrl+0"
        context: Qt.WindowShortcut
        onActivated: if (win.docController) win.docController.zoomReset()
    }
    Shortcut {
        sequence: StandardKey.SaveAs
        context: Qt.WindowShortcut
        onActivated: if (win.pageCount > 0 || win.hasLocalFile) savePdfDialog.open()
    }

    FileDialog {
        id: savePdfDialog
        title: ClarityStrings.pdfDownload
        fileMode: FileDialog.SaveFile
        defaultSuffix: "pdf"
        nameFilters: ["PDF Documents (*.pdf)"]
        onAccepted: {
            if (win.docController && typeof win.docController.saveAsFile === "function") {
                win.docController.saveAsFile(selectedFile.toString())
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Clarity Document Header
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight
            color: ClarityTokens.surfaceSidebar

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.composerFile
                    size: 18
                    color: ClarityTokens.accent
                }

                Text {
                    objectName: "pdfWindowTitleText"
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: win.title
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }

                // Page X of Y indicator
                Rectangle {
                    objectName: "pdfPageCounterPill"
                    visible: win.pageCount > 0
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 26
                    implicitWidth: pageCounterTxt.implicitWidth + ClarityTokens.space_s16

                    Text {
                        id: pageCounterTxt
                        objectName: "pdfPageCounterText"
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: ClarityStrings.format(ClarityStrings.pdfPageOf, {
                            current: win.currentPage,
                            total: win.pageCount
                        })
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }
                }

                // Zoom controls (Zoom Out · % · Zoom In · Fit)
                RowLayout {
                    visible: win.pageCount > 0
                    spacing: ClarityTokens.space_s4

                    ClarityButton {
                        objectName: "pdfZoomOutBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        implicitWidth: 30
                        enabled: win.zoomFactor > 0.51
                        text: "−"
                        accessibleLabel: ClarityStrings.boardZoomOut
                        onClicked: if (win.docController) win.docController.zoomOut()
                    }

                    ClarityButton {
                        objectName: "pdfZoomResetBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        text: win.zoomPercent + "%"
                        accessibleLabel: ClarityStrings.boardZoomReset
                        onClicked: if (win.docController) win.docController.zoomReset()
                    }

                    ClarityButton {
                        objectName: "pdfZoomInBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        implicitWidth: 30
                        enabled: win.zoomFactor < 2.99
                        text: "+"
                        accessibleLabel: ClarityStrings.boardZoomIn
                        onClicked: if (win.docController) win.docController.zoomIn()
                    }
                }

                // Save PDF…
                ClarityButton {
                    objectName: "pdfSaveBtn"
                    visible: win.pageCount > 0
                    variant: "secondary"
                    implicitHeight: 32
                    iconSource: ClarityIcons.docExport
                    text: ClarityStrings.pdfDownload
                    onClicked: savePdfDialog.open()
                }

                // Attached independent Discussion toggle
                ClarityButton {
                    objectName: "pdfDiscussionToggleBtn"
                    visible: win.hasDiscussion
                    variant: "secondary"
                    active: win.discussionVisible
                    implicitHeight: 32
                    iconSource: ClarityIcons.spacesDiscussion
                    text: ClarityStrings.spacesDiscussion
                    onClicked: if (win.docController) win.docController.toggleDiscussion()
                }

                // `⋯` Overflow menu (Reload + Open in browser ↗ moved out of primary bar!)
                ClarityButton {
                    id: pdfMoreBtn
                    objectName: "pdfMoreMenuBtn"
                    variant: "icon"
                    implicitWidth: 32
                    implicitHeight: 32
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.timelineMoreActions
                    onClicked: pdfOverflowMenu.popup(0, height + 2)

                    Menu {
                        id: pdfOverflowMenu
                        objectName: "pdfOverflowMenu"

                        MenuItem {
                            objectName: "pdfReloadMenuItem"
                            enabled: !win.isLoading
                            text: ClarityStrings.officeReload
                            onTriggered: {
                                if (win.docController && typeof win.docController.reloadDocument === "function") {
                                    win.docController.reloadDocument()
                                } else if (win.docController && typeof win.docController.reloadPdf === "function") {
                                    win.docController.reloadPdf()
                                }
                            }
                        }

                        MenuItem {
                            objectName: "pdfOpenBrowserMenuItem"
                            visible: win.hasWebUrl
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.officeOpenInBrowser + " ↗"
                            onTriggered: if (win.docController) win.docController.openInBrowser()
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

        // Body: Native Multi-Page PDF Canvas + Toggleable Discussion Drawer
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: ClarityTokens.surfaceSidebar

                // Multi-page PDF viewer (vertical + horizontal pan/scroll when zoomed > 100%)
                ListView {
                    id: pdfPageList
                    objectName: "pdfPageListView"
                    readonly property real basePageWidth: Math.min(760, Math.max(460, width - 80))
                    readonly property real zoomedPageWidth: Math.round(basePageWidth * win.zoomFactor)

                    visible: win.pageCount > 0 && (!win.isLoading || win.renderRevision > 0)
                    anchors.fill: parent
                    clip: true
                    model: win.pageCount
                    spacing: ClarityTokens.space_s20
                    topMargin: ClarityTokens.space_s24
                    bottomMargin: ClarityTokens.space_s24
                    flickableDirection: Flickable.HorizontalAndVerticalFlick
                    contentWidth: Math.max(width, zoomedPageWidth + 48)
                    boundsBehavior: Flickable.StopAtBounds

                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                    ScrollBar.horizontal: ScrollBar { policy: ScrollBar.AsNeeded }

                    onContentYChanged: {
                        const midY = contentY + height * 0.35
                        const idx = indexAt(contentWidth * 0.5, midY)
                        if (idx >= 0 && win.docController) {
                            win.docController.setCurrentPage(idx + 1)
                        }
                    }

                    delegate: Item {
                        required property int index
                        readonly property real pageWidth: pdfPageList.zoomedPageWidth
                        readonly property real pageHeight: Math.round(pageWidth * 1.414)

                        width: pdfPageList.contentWidth
                        height: pageCard.height

                        Rectangle {
                            id: pageCard
                            objectName: "pdfPageCard_" + index
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: parent.pageWidth
                            height: pageImg.status === Image.Ready && pageImg.implicitWidth > 0
                                    ? Math.round(width * (pageImg.implicitHeight / pageImg.implicitWidth))
                                    : parent.pageHeight
                            radius: ClarityTokens.radius_r6
                            color: "#FFFFFF"
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                            clip: true

                            Image {
                                id: pageImg
                                objectName: "pdfPageImage_" + index
                                anchors.fill: parent
                                asynchronous: true
                                cache: true
                                smooth: true
                                fillMode: Image.PreserveAspectFit
                                source: (win.documentId.length > 0 && win.renderRevision > 0)
                                        ? ("image://alkemio-pdf/" + win.documentId + "/" + index + "/" + win.zoomPercent + "/" + win.renderRevision)
                                        : ""
                            }

                            // Subtle page number pill at bottom-right
                            Rectangle {
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                anchors.margins: ClarityTokens.space_s8
                                radius: ClarityTokens.radius_capsule
                                color: "#D91A1D21"
                                implicitHeight: 22
                                implicitWidth: pageBadgeTxt.implicitWidth + ClarityTokens.space_s12

                                Text {
                                    id: pageBadgeTxt
                                    anchors.centerIn: parent
                                    textFormat: Text.PlainText
                                    text: String(index + 1)
                                    color: "#FFFFFF"
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }
                        }
                    }
                }

                // Calm dismissible inline reload-error banner (keeps live valid PDF visible!)
                Rectangle {
                    objectName: "pdfInlineErrorBanner"
                    visible: !win.isLoading && win.errorText.length > 0 && win.pageCount > 0
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: ClarityTokens.space_s12
                    implicitHeight: inlineErrRow.implicitHeight + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceOverlay
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.danger
                    z: 20

                    RowLayout {
                        id: inlineErrRow
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        Text {
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: win.errorText
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            wrapMode: Text.Wrap
                        }

                        ClarityButton {
                            objectName: "pdfInlineRetryBtn"
                            variant: "secondary"
                            implicitHeight: 26
                            text: ClarityStrings.officeReload
                            onClicked: {
                                if (win.docController && typeof win.docController.reloadDocument === "function") {
                                    win.docController.reloadDocument()
                                }
                            }
                        }

                        ClarityButton {
                            objectName: "pdfInlineDismissBtn"
                            variant: "icon"
                            implicitHeight: 26
                            implicitWidth: 26
                            iconSource: ClarityIcons.actionClose
                            accessibleLabel: ClarityStrings.inspectorClose
                            onClicked: {
                                if (win.docController && typeof win.docController.clearError === "function") {
                                    win.docController.clearError()
                                }
                            }
                        }
                    }
                }

                // Loading state (shown only before first valid PDF page loads)
                ColumnLayout {
                    objectName: "pdfLoadingState"
                    visible: win.isLoading && win.pageCount === 0
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s12

                    BusyIndicator {
                        Layout.alignment: Qt.AlignHCenter
                        running: win.isLoading
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: ClarityStrings.pdfLoading
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_body
                    }
                }

                // Full-screen error state (only when no valid PDF is loaded yet)
                ColumnLayout {
                    objectName: "pdfErrorState"
                    visible: !win.isLoading && win.errorText.length > 0 && win.pageCount === 0
                    anchors.centerIn: parent
                    width: Math.min(460, parent.width - ClarityTokens.space_s32)
                    spacing: ClarityTokens.space_s12

                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: win.errorText
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_body
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: ClarityTokens.space_s8

                        ClarityButton {
                            objectName: "pdfRetryBtn"
                            variant: "primary"
                            implicitHeight: 34
                            text: ClarityStrings.officeReload
                            onClicked: {
                                if (win.docController && typeof win.docController.reloadDocument === "function") {
                                    win.docController.reloadDocument()
                                } else if (win.docController && typeof win.docController.reloadPdf === "function") {
                                    win.docController.reloadPdf()
                                }
                            }
                        }

                        ClarityButton {
                            objectName: "pdfErrorSaveBtn"
                            visible: win.hasLocalFile
                            variant: "secondary"
                            implicitHeight: 34
                            iconSource: ClarityIcons.docExport
                            text: ClarityStrings.pdfDownload
                            onClicked: savePdfDialog.open()
                        }

                        ClarityButton {
                            objectName: "pdfErrorBrowserBtn"
                            visible: win.hasWebUrl
                            variant: "secondary"
                            implicitHeight: 34
                            iconSource: ClarityIcons.messageExternalLink
                            text: ClarityStrings.officeOpenInBrowser
                            onClicked: if (win.docController) win.docController.openInBrowser()
                        }
                    }
                }

                // Subtle save confirmation toast (`ClarityStrings.pdfSavedTo`)
                Rectangle {
                    objectName: "pdfSavedToast"
                    readonly property string savedName:
                        (win.docController && win.docController.lastSavedFilename)
                        ? String(win.docController.lastSavedFilename) : ""
                    visible: savedName.length > 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: ClarityTokens.space_s16
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceOverlay
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 30
                    implicitWidth: savedToastTxt.implicitWidth + ClarityTokens.space_s20

                    Text {
                        id: savedToastTxt
                        objectName: "pdfSavedToastText"
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: ClarityStrings.format(ClarityStrings.pdfSavedTo, { filename: parent.savedName })
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }
                }
            }

            // Attached independent Discussion Drawer (`ADR-0018`, slot `"pdf:<docId>"`)
            SpaceDiscussionDrawer {
                id: pdfDiscussionDrawer
                objectName: "pdfDiscussionDrawer"
                visible: win.discussionVisible
                Layout.preferredWidth: 340
                Layout.fillHeight: true
                drawerTitle: ClarityStrings.spacesDiscussion + " · " + win.title
                timelineModel: win.discussionCtrl ? win.discussionCtrl.timeline : null
                roomId: win.discussionCtrl ? win.discussionCtrl.roomId : ""
                signalOwner: win.discussionCtrl
                onCloseRequested: function() {
                    if (win.docController) win.docController.toggleDiscussion()
                }
                onSendMessage: function(text) {
                    if (win.discussionCtrl) win.discussionCtrl.sendMessage(text)
                }
                onLinkClicked: (url) => {
                    if (win.appController && typeof win.appController.openLink === "function") {
                        win.appController.openLink(url)
                    }
                }
            }
        }
    }
}
