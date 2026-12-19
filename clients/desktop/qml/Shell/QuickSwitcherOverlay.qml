import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// In-window 640 px Quick Switcher Palette (`Ctrl+K`, Clarity §3.9 & §6.9):
// Upper-third overlay ranking both Chats and Folders via Rust `quick_switcher_search`,
// full Up/Down keyboard navigation, Return to open, Escape to close.
Item {
    id: root

    property var appController: null
    property bool open: false
    property int selectedIndex: 0

    function show(initialQuery) {
        open = true
        selectedIndex = 0
        queryField.text = initialQuery || ""
        if (appController) appController.searchQuickSwitcher(queryField.text)
        queryField.forceActiveFocus()
    }

    function hide() {
        open = false
    }

    function moveSelection(delta) {
        const count = resultsList.count
        if (count <= 0) {
            selectedIndex = 0
            return
        }
        selectedIndex = ((selectedIndex + delta) % count + count) % count
        resultsList.positionViewAtIndex(selectedIndex, ListView.Contain)
    }

    function acceptSelection() {
        if (appController && resultsList.count > 0) {
            appController.activateQuickSwitcherIndex(selectedIndex)
        }
        hide()
    }

    anchors.fill: parent
    visible: open
    z: 180

    // Scrim backdrop
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, ClarityTokens.dark ? 0.52 : 0.28)

        MouseArea {
            anchors.fill: parent
            onClicked: root.hide()
        }
    }

    // 640 px upper-third palette card
    ClarityCard {
        id: paletteCard
        width: Math.min(640, parent.width - ClarityTokens.space_s32 * 2)
        height: Math.min(460, paletteCol.implicitHeight + ClarityTokens.space_s16)
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(48, Math.round(parent.height * 0.14))
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r20
        elevation: 2

        ColumnLayout {
            id: paletteCol
            anchors.fill: parent
            spacing: 0

            // Search input row
            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 52
                Layout.leftMargin: ClarityTokens.space_s16
                Layout.rightMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s12

                ClarityIcon {
                    iconUrl: ClarityIcons.actionSearch
                    size: 18
                    color: ClarityTokens.textTertiary
                }

                TextField {
                    id: queryField
                    objectName: "quickSwitcherInput"
                    Layout.fillWidth: true
                    leftPadding: 6
                    placeholderText: ClarityStrings.quickSwitcherPlaceholder
                    color: ClarityTokens.textPrimary
                    placeholderTextColor: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_title
                    background: null
                    onTextChanged: {
                        root.selectedIndex = 0
                        if (root.appController) root.appController.searchQuickSwitcher(text)
                    }
                    Keys.onPressed: (event) => {
                        if (event.key === Qt.Key_Down) {
                            root.moveSelection(1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Up) {
                            root.moveSelection(-1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            root.acceptSelection()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                            root.hide()
                            event.accepted = true
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            // Ranked results (Folders + Chats)
            ListView {
                id: resultsList
                objectName: "quickSwitcherResultsList"
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(340, Math.max(56, count * 48))
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s8
                model: root.appController ? root.appController.quickSwitcher : null

                delegate: Item {
                    id: qsRow
                    required property int index
                    required property string kind
                    required property string itemId
                    required property string title
                    required property string subtitle
                    required property string avatarMxc
                    required property string avatarMonogram
                    required property int avatarColorIndex
                    required property string iconEmoji
                    required property int unreadCount
                    required property bool isMuted

                    readonly property bool isSelected: root.selectedIndex === index

                    width: ListView.view.width
                    height: 48

                    Rectangle {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s8
                        radius: ClarityTokens.radius_r10
                        color: qsRow.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (qsHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler {
                            id: qsHover
                            onHoveredChanged: if (hovered) root.selectedIndex = qsRow.index
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedIndex = qsRow.index
                                root.acceptSelection()
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s12
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            // Chat avatar OR Folder badge
                            Item {
                                Layout.preferredWidth: 32
                                Layout.preferredHeight: 32

                                ClarityAvatar {
                                    visible: qsRow.kind === "chat"
                                    anchors.centerIn: parent
                                    mxcUri: qsRow.avatarMxc
                                    monogram: qsRow.avatarMonogram
                                    colorIndex: qsRow.avatarColorIndex
                                    size: 32
                                    ringColor: ClarityTokens.surfaceOverlay
                                }

                                Rectangle {
                                    visible: qsRow.kind === "folder"
                                    anchors.fill: parent
                                    radius: ClarityTokens.radius_r10
                                    color: ClarityTokens.surfaceRaised

                                    Text {
                                        visible: qsRow.iconEmoji.length > 0
                                        anchors.centerIn: parent
                                        text: qsRow.iconEmoji
                                        font.pixelSize: 16
                                    }

                                    ClarityIcon {
                                        visible: qsRow.iconEmoji.length === 0
                                        anchors.centerIn: parent
                                        iconUrl: ClarityIcons.actionFolder
                                        size: 16
                                        color: ClarityTokens.accent
                                    }
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        text: qsRow.title
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        visible: qsRow.kind === "folder"
                                        radius: ClarityTokens.radius_r4
                                        color: ClarityTokens.surfaceRaised
                                        implicitHeight: 18
                                        implicitWidth: kindLbl.implicitWidth + ClarityTokens.space_s8

                                        Text {
                                            id: kindLbl
                                            anchors.centerIn: parent
                                            text: ClarityStrings.quickSwitcherFolders
                                            color: ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                        }
                                    }
                                }

                                Text {
                                    visible: qsRow.subtitle.length > 0
                                    Layout.fillWidth: true
                                    text: qsRow.subtitle
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    elide: Text.ElideRight
                                }
                            }

                            ClarityBadge {
                                count: qsRow.unreadCount
                                muted: qsRow.isMuted
                            }
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            // Footer keyboard hint (Clarity §3.9)
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 34

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: ClarityTokens.space_s16
                    text: ClarityStrings.quickSwitcherFooterHint
                    color: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_caption
                }
            }
        }
    }
}
