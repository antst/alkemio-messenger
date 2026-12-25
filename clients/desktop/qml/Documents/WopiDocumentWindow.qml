import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity
import Alkemio.App

// Isolated Collabora Office (`WOPI`) Pop-Out Window (`ADR-0018`):
// - Independent top-level OS Window (`1160x780`)
// - Hosts `WopiWebHost` (ephemeral origin-allowlisted `WebEngineView` when Qt6WebEngineQuick
//   is installed, or clean Clarity metadata/fallback surface in headless/non-WebEngine builds)
// - Always carries its own toggleable attached Discussion drawer ("a discussion never floats alone")
// - Explicit `textFormat: Text.PlainText` on ALL untrusted text.
Window {
    id: root
    objectName: "wopiDocumentWindow"

    property var appController: null
    property var docController: null
    property string documentId: ""

    readonly property var wopi: docController
    readonly property string docType: (wopi && wopi.docType) ? String(wopi.docType) : "office_text"
    readonly property string docTitle: (wopi && wopi.title) ? String(wopi.title) : ClarityStrings.officeTypeText
    readonly property bool hasLoadError: Boolean(wopi && wopi.errorText && String(wopi.errorText).length > 0)
    readonly property bool hasLoadedSession: Boolean(wopi && wopi.editorUrl && String(wopi.editorUrl).length > 0)
    // Opus R3 polish: Keep "View only" visible during a background refresh error while the read-only
    // editor is still loaded; hide ONLY when the initial session failed to load (`!hasLoadedSession`).
    readonly property bool isViewOnly: Boolean(wopi && hasLoadedSession && !wopi.canEdit && !wopi.loading)
    readonly property bool hasWebUrl: Boolean(wopi && wopi.hasWebUrl)
    readonly property string verifiedHost: (wopi && wopi.verifiedHost) ? String(wopi.verifiedHost) : ""
    readonly property bool hasDiscussion: Boolean(wopi && wopi.hasDiscussion)
    readonly property bool discussionOpen: Boolean(wopi && wopi.discussionVisible)

    function iconForOfficeType(t) {
        if (t === "office_sheet") return ClarityIcons.docOfficeSheet
        if (t === "office_slides") return ClarityIcons.docOfficeSlides
        if (t === "office_drawing") return ClarityIcons.docOfficeDrawing
        return ClarityIcons.docOfficeText
    }

    function labelForOfficeType(t) {
        if (t === "office_sheet") return ClarityStrings.officeTypeSheet
        if (t === "office_slides") return ClarityStrings.officeTypeSlides
        if (t === "office_drawing") return ClarityStrings.officeTypeDrawing
        return ClarityStrings.officeTypeText
    }

    visible: true
    flags: Qt.Window
    modality: Qt.NonModal
    width: 1160
    height: 780
    minimumWidth: 640
    minimumHeight: 440
    color: ClarityTokens.surfaceCanvas
    title: docTitle + " — " + ClarityStrings.appName

    onClosing: {
        if (appController && documentId.length > 0) {
            appController.closeDocumentWindow(documentId)
        } else if (wopi && typeof wopi.closeSession === "function") {
            wopi.closeSession()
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

    Shortcut {
        sequence: ClarityCommands.chord_closeWindow
        context: Qt.WindowShortcut
        onActivated: root.close()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Clarity Window Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: root.iconForOfficeType(root.docType)
                    size: 16
                    color: ClarityTokens.accent
                }

                Text {
                    objectName: "wopiWindowTitleText"
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: root.docTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                    elide: Text.ElideRight
                }

                // View-Only Badge
                Rectangle {
                    objectName: "wopiViewOnlyBadge"
                    visible: root.isViewOnly
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.warning
                    implicitHeight: 24
                    implicitWidth: viewOnlyRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: viewOnlyRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s4

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.docViewOnly
                            size: 12
                            color: ClarityTokens.warning
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            textFormat: Text.PlainText
                            text: ClarityStrings.officeViewOnly
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }
                    }
                }

                // Verified Collabora Host Indicator Pill
                Rectangle {
                    objectName: "wopiVerifiedHostBadge"
                    visible: root.verifiedHost.length > 0
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 24
                    implicitWidth: hostRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: hostRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s4

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.statusLock
                            size: 11
                            color: ClarityTokens.success
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            textFormat: Text.PlainText
                            text: root.verifiedHost
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }
                    }
                }

                ClarityButton {
                    objectName: "wopiDiscussionToggleBtn"
                    visible: root.hasDiscussion
                    variant: "secondary"
                    implicitHeight: 30
                    active: root.discussionOpen
                    iconSource: ClarityIcons.spacesDiscussion
                    text: ClarityStrings.spacesDiscussion
                    onClicked: if (root.wopi) root.wopi.toggleDiscussion()
                }

                // `⋯` Overflow menu (manual Reload + Open in browser ↗ moved out of primary bar)
                ClarityButton {
                    id: wopiMoreBtn
                    objectName: "wopiMoreMenuBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.timelineMoreActions
                    onClicked: wopiOverflowMenu.popup(0, height + 2)

                    Menu {
                        id: wopiOverflowMenu
                        objectName: "wopiOverflowMenu"

                        MenuItem {
                            objectName: "wopiReloadMenuItem"
                            text: ClarityStrings.officeReload
                            onTriggered: if (root.wopi) root.wopi.reloadSession()
                        }

                        MenuItem {
                            objectName: "wopiOpenBrowserMenuItem"
                            visible: root.hasWebUrl
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.officeOpenInBrowser + " ↗"
                            onTriggered: if (root.wopi) root.wopi.openInBrowser()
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

        // Inline Error Banner ONLY (single `View only` badge lives in header — never repeat 4x!)
        Rectangle {
            visible: Boolean(root.wopi && root.wopi.errorText && root.wopi.errorText.length > 0)
            objectName: "wopiStatusBanner"
            Layout.fillWidth: true
            Layout.preferredHeight: 36
            color: Qt.rgba(ClarityTokens.danger.r, ClarityTokens.danger.g, ClarityTokens.danger.b, 0.12)

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s8

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: (root.wopi && root.wopi.errorText) ? String(root.wopi.errorText) : ""
                    color: ClarityTokens.danger
                    font.pixelSize: ClarityTokens.fontSize_caption
                    elide: Text.ElideRight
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

        // Main Split: Isolated Collabora WOPI WebView Host | Toggleable Attached Discussion Drawer
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            WopiWebHost {
                id: webHost
                objectName: "wopiWebHost"
                Layout.fillWidth: true
                Layout.fillHeight: true
                wopiController: root.wopi
                officeTypeLabel: root.labelForOfficeType(root.docType)
                officeTypeIcon: root.iconForOfficeType(root.docType)
            }

            SpaceDiscussionDrawer {
                id: wopiDiscussionDrawer
                objectName: "wopiDiscussionDrawer"
                visible: root.hasDiscussion && root.discussionOpen
                Layout.preferredWidth: 340
                Layout.fillHeight: true
                drawerTitle: ClarityStrings.spacesDiscussion + " · " + root.docTitle
                timelineModel: root.wopi ? root.wopi.discussionTimeline : null
                roomId: root.wopi ? root.wopi.discussionRoomId : ""
                authState: (root.appController && root.appController.authState) ? root.appController.authState : "ready"
                signalOwner: root.wopi
                onSendMessage: function(txt) {
                    if (root.wopi) root.wopi.sendDiscussionMessage(txt)
                }
                onCloseRequested: function() {
                    if (root.wopi) root.wopi.discussionVisible = false
                }
                onLinkClicked: (url) => {
                    if (root.appController && typeof root.appController.openLink === "function") {
                        root.appController.openLink(url)
                    }
                }
            }
        }
    }
}
