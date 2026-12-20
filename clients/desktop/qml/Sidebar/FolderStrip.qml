import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Data-driven Unified Folder Strip (Clarity §6.2 & §6.3):
// Renders built-ins + custom user folders from `AlkemioApp.folders` with emoji,
// per-folder unread counts (accent for unmuted, grey for muted-only), "+" button,
// overflow "More folders" menu with unread indicator dot, and chip context menu.
Item {
    id: root

    property var appController: null

    signal newFolderRequested()
    signal editFolderRequested(string folderId)

    readonly property string selectedFolderId: appController ? appController.selectedFolderId : "all"
    readonly property bool isOverflowing: stripFlick.contentWidth > stripFlick.width + 2

    function scrollToEnd() {
        stripFlick.contentX = Math.max(0, stripFlick.contentWidth - stripFlick.width)
    }

    function ensureSelectedVisible() {
        for (let i = 0; i < folderRepeater.count; ++i) {
            const item = folderRepeater.itemAt(i)
            if (item && item.folderId === selectedFolderId) {
                const left = item.x + folderRow.x
                const right = left + item.width + ClarityTokens.space_s8
                if (left < stripFlick.contentX + ClarityTokens.space_s8) {
                    stripFlick.contentX = Math.max(0, left - ClarityTokens.space_s12)
                } else if (right > stripFlick.contentX + stripFlick.width) {
                    stripFlick.contentX = Math.min(
                        Math.max(0, stripFlick.contentWidth - stripFlick.width),
                        right - stripFlick.width + ClarityTokens.space_s8)
                }
                break
            }
        }
    }

    onSelectedFolderIdChanged: Qt.callLater(ensureSelectedVisible)

    implicitHeight: 34
    height: 34

    RowLayout {
        anchors.fill: parent
        spacing: 0

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Flickable {
                id: stripFlick
                anchors.fill: parent
                contentWidth: folderRow.implicitWidth + ClarityTokens.space_s16
                clip: true
                flickableDirection: Flickable.HorizontalFlick

                Row {
                    id: folderRow
                    x: ClarityTokens.space_s12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: ClarityTokens.space_s2

                    Repeater {
                        id: folderRepeater
                        model: root.appController ? root.appController.folders : null

                    ClarityPill {
                        id: folderChip
                        required property string folderId
                        required property string kind
                        required property string title
                        required property string iconEmoji
                        required property bool isCustom
                        required property bool showsUnreadCount
                        required property int unreadChatCount
                        required property int mutedUnreadChatCount

                        text: title
                        emoji: iconEmoji
                        selected: root.selectedFolderId === folderId
                        // "All" carries no badge (rail already shows total); built-ins & custom show unread counts.
                        badgeCount: (kind === "all" || !showsUnreadCount)
                                    ? 0
                                    : (unreadChatCount > 0 ? unreadChatCount : mutedUnreadChatCount)
                        mutedBadge: unreadChatCount === 0 && mutedUnreadChatCount > 0
                        accessibleLabel: title + (badgeCount > 0 ? (" " + badgeCount) : "")

                        onClicked: {
                            if (root.appController) root.appController.selectFolder(folderId)
                        }

                        TapHandler {
                            acceptedButtons: Qt.RightButton
                            onTapped: {
                                chipMenu.targetFolderId = folderChip.folderId
                                chipMenu.targetIsCustom = folderChip.isCustom
                                chipMenu.targetTitle = folderChip.title
                                chipMenu.openAnchoredTo(folderChip)
                            }
                        }
                    }
                }

                // Inline "+" chip when strip fits without overflow
                ClarityButton {
                    visible: !root.isOverflowing
                    variant: "icon"
                    implicitWidth: 26
                    implicitHeight: 26
                    cornerRadius: 13
                    iconSource: ClarityIcons.actionPlus
                    accessibleLabel: ClarityStrings.foldersNewFolder
                    onClicked: root.newFolderRequested()
                }
            }
        }

            // Smooth 16 px left edge fade when horizontally scrolled
            Rectangle {
                visible: stripFlick.contentX > 2
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 16
                z: 5
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: ClarityTokens.surfaceSidebar }
                    GradientStop { position: 1.0; color: "transparent" }
                }
            }

            // Smooth 16 px right edge fade when more folders sit to the right
            Rectangle {
                visible: stripFlick.contentX + stripFlick.width < stripFlick.contentWidth - 2
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 16
                z: 5
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 1.0; color: ClarityTokens.surfaceSidebar }
                }
            }
        }

        // Trailing overflow / all-folders button (pinned when strip overflows, Clarity §6.3)
        Item {
            visible: root.isOverflowing
            Layout.preferredWidth: 34
            Layout.fillHeight: true

            ClarityButton {
                id: overflowBtn
                anchors.centerIn: parent
                variant: "icon"
                implicitWidth: 26
                implicitHeight: 26
                cornerRadius: 13
                iconSource: ClarityIcons.actionMore
                accessibleLabel: ClarityStrings.foldersMoreFolders
                onClicked: overflowFlyout.openAnchoredTo(overflowBtn)
            }

            Rectangle {
                visible: root.appController && root.appController.folders && Boolean(root.appController.folders.hasCustomUnread)
                width: 6
                height: 6
                radius: 3
                color: ClarityTokens.accent
                anchors.top: overflowBtn.top
                anchors.right: overflowBtn.right
                anchors.topMargin: 2
                anchors.rightMargin: 2
            }
        }
    }

    // Overflow "All folders" menu flyout
    ClarityFlyout {
        id: overflowFlyout
        width: 220

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s4

            Repeater {
                model: root.appController ? root.appController.folders : null

                ClarityButton {
                    required property string folderId
                    required property string title
                    required property string iconEmoji
                    required property int unreadChatCount

                    Layout.fillWidth: true
                    variant: "ghost"
                    implicitHeight: 32
                    active: root.selectedFolderId === folderId
                    text: (iconEmoji.length > 0 ? (iconEmoji + " ") : "") + title +
                          (unreadChatCount > 0 ? (" (" + unreadChatCount + ")") : "")
                    onClicked: {
                        if (root.appController) root.appController.selectFolder(folderId)
                        overflowFlyout.close()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.actionFolderPlus
                text: ClarityStrings.foldersNewFolder
                onClicked: {
                    overflowFlyout.close()
                    root.newFolderRequested()
                }
            }
        }
    }

    // Right-click folder chip context flyout
    ClarityFlyout {
        id: chipMenu
        width: 200

        property string targetFolderId: ""
        property bool targetIsCustom: false
        property string targetTitle: ""

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s4

            ClarityButton {
                visible: chipMenu.targetIsCustom
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.messageEdit
                text: ClarityStrings.foldersEditFolder
                onClicked: {
                    chipMenu.close()
                    root.editFolderRequested(chipMenu.targetFolderId)
                }
            }

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.actionCheckDouble
                text: ClarityStrings.foldersMarkAllRead
                onClicked: {
                    if (root.appController) root.appController.markFolderRead(chipMenu.targetFolderId)
                    chipMenu.close()
                }
            }

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.actionFolderPlus
                text: ClarityStrings.foldersNewFolder
                onClicked: {
                    chipMenu.close()
                    root.newFolderRequested()
                }
            }

            Rectangle {
                visible: chipMenu.targetIsCustom
                Layout.fillWidth: true
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            ClarityButton {
                visible: chipMenu.targetIsCustom
                Layout.fillWidth: true
                variant: "danger"
                implicitHeight: 32
                iconSource: ClarityIcons.messageDelete
                text: ClarityStrings.foldersDeleteFolder
                onClicked: {
                    if (root.appController) root.appController.deleteFolder(chipMenu.targetFolderId)
                    chipMenu.close()
                }
            }
        }
    }
}
