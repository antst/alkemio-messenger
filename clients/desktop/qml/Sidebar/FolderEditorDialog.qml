import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// In-window 440 px Create / Edit Custom Chat Folder Dialog (Clarity §6.4).
ClarityDialog {
    id: root

    property var appController: null
    property string editingFolderId: ""
    property string selectedEmoji: "🚀"
    property bool showsUnreadCount: true
    property var selectedRoomIds: []
    property var candidateRooms: []

    readonly property bool isEditing: editingFolderId.length > 0
    readonly property var presetEmojis: ["🚀", "🌍", "💼", "⭐", "🔥", "📚", "🎯", "💬"]

    width: 440
    title: isEditing ? ClarityStrings.foldersEditFolder : ClarityStrings.foldersNewFolder

    function openCreate(preselectedRoomId) {
        editingFolderId = ""
        nameField.text = ""
        selectedEmoji = "🚀"
        showsUnreadCount = true
        candidateRooms = appController ? appController.rooms.allRoomsForPicker() : []
        selectedRoomIds = (preselectedRoomId && preselectedRoomId.length > 0) ? [preselectedRoomId] : []
        open()
        nameField.forceActiveFocus()
    }

    function openEdit(folderId) {
        if (!appController) return
        const info = appController.folders.folderInfo(folderId)
        editingFolderId = folderId
        nameField.text = info.title || ""
        selectedEmoji = info.iconEmoji || ""
        showsUnreadCount = info.showsUnreadCount !== undefined ? info.showsUnreadCount : true
        candidateRooms = appController.rooms.allRoomsForPicker()
        const pre = []
        for (let i = 0; i < candidateRooms.length; ++i) {
            const fids = candidateRooms[i].folderIds || []
            if (fids.indexOf(folderId) >= 0) pre.push(candidateRooms[i].roomId)
        }
        selectedRoomIds = pre
        open()
        nameField.forceActiveFocus()
    }

    function toggleRoomSelection(roomId) {
        const next = selectedRoomIds.slice()
        const idx = next.indexOf(roomId)
        if (idx >= 0) next.splice(idx, 1)
        else next.push(roomId)
        selectedRoomIds = next
    }

    ColumnLayout {
        width: parent.width
        spacing: ClarityTokens.space_s12

        // Folder name input
        TextField {
            id: nameField
            objectName: "folderNameField"
            Layout.fillWidth: true
            placeholderText: ClarityStrings.foldersNamePlaceholder
            color: ClarityTokens.textPrimary
            placeholderTextColor: ClarityTokens.textTertiary
            font.pixelSize: ClarityTokens.fontSize_body
            padding: ClarityTokens.space_s8
            background: Rectangle {
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceRaised
                border.width: nameField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                border.color: nameField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
            }
        }

        // Quick emoji picker row
        Flow {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s4

            Repeater {
                model: root.presetEmojis

                ClarityPill {
                    required property string modelData
                    emoji: modelData
                    selected: root.selectedEmoji === modelData
                    onClicked: root.selectedEmoji = (root.selectedEmoji === modelData ? "" : modelData)
                }
            }
        }

        // Included chats checklist
        Text {
            text: ClarityStrings.foldersSelectChats
            color: ClarityTokens.textSecondary
            font.pixelSize: ClarityTokens.fontSize_caption
            font.weight: ClarityTokens.fontWeight_caption
        }

        ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: 180
            clip: true
            model: root.candidateRooms

            delegate: Item {
                required property var modelData
                readonly property bool isChecked: root.selectedRoomIds.indexOf(modelData.roomId) >= 0

                width: ListView.view.width
                height: 40

                Rectangle {
                    anchors.fill: parent
                    radius: ClarityTokens.radius_r6
                    color: rowHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                    HoverHandler { id: rowHover }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.toggleRoomSelection(modelData.roomId)
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityAvatar {
                            monogram: modelData.monogram || "?"
                            colorIndex: modelData.colorIndex || 0
                            size: ClarityTokens.avatar_compact
                            ringColor: ClarityTokens.surfaceOverlay
                        }

                        Text {
                            Layout.fillWidth: true
                            text: modelData.title || ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            elide: Text.ElideRight
                        }

                        Rectangle {
                            width: 18
                            height: 18
                            radius: 4
                            color: isChecked ? ClarityTokens.accent : "transparent"
                            border.width: isChecked ? 0 : 1.5
                            border.color: ClarityTokens.textTertiary

                            ClarityIcon {
                                visible: isChecked
                                anchors.centerIn: parent
                                iconUrl: ClarityIcons.actionCheck
                                size: 12
                                color: ClarityTokens.textOnAccent
                            }
                        }
                    }
                }
            }
        }

        // Show unread count toggle
        RowLayout {
            Layout.fillWidth: true

            Text {
                Layout.fillWidth: true
                text: ClarityStrings.foldersShowUnreadCount
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
            }

            AbstractButton {
                id: unreadToggle
                checkable: true
                checked: root.showsUnreadCount
                implicitWidth: 40
                implicitHeight: 22
                focusPolicy: Qt.StrongFocus
                Accessible.role: Accessible.CheckBox
                Accessible.name: ClarityStrings.foldersShowUnreadCount
                onToggled: root.showsUnreadCount = checked

                background: Rectangle {
                    radius: height / 2
                    color: unreadToggle.checked ? ClarityTokens.accent : ClarityTokens.surfaceRaised
                    border.width: unreadToggle.activeFocus ? 2 : (unreadToggle.checked ? 0 : Clarity.hairline(Screen.devicePixelRatio))
                    border.color: unreadToggle.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

                    Behavior on color {
                        enabled: Clarity.fastMs > 0
                        ColorAnimation { duration: Clarity.fastMs }
                    }

                    Rectangle {
                        width: 18
                        height: 18
                        radius: 9
                        y: 2
                        x: unreadToggle.checked ? (parent.width - width - 2) : 2
                        color: "#FFFFFF"

                        Behavior on x {
                            enabled: Clarity.fastMs > 0
                            NumberAnimation { duration: Clarity.fastMs }
                        }
                    }
                }
            }
        }

        // Footer actions
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: ClarityTokens.space_s8
            spacing: ClarityTokens.space_s8

            ClarityButton {
                visible: root.isEditing
                variant: "danger"
                text: ClarityStrings.foldersDeleteFolder
                onClicked: {
                    if (root.appController) root.appController.deleteFolder(root.editingFolderId)
                    root.close()
                }
            }

            Item { Layout.fillWidth: true }

            ClarityButton {
                variant: "ghost"
                text: ClarityStrings.signinCancel
                onClicked: root.close()
            }

            ClarityButton {
                objectName: "saveFolderButton"
                variant: "primary"
                implicitHeight: 34
                enabled: nameField.text.trim().length > 0
                text: root.isEditing ? ClarityStrings.mediaSave : ClarityStrings.newChatCreate
                onClicked: {
                    if (!root.appController) return
                    if (root.isEditing) {
                        root.appController.updateFolder(
                            root.editingFolderId, nameField.text.trim(), root.selectedEmoji, root.showsUnreadCount)
                        for (let i = 0; i < root.candidateRooms.length; ++i) {
                            const rid = root.candidateRooms[i].roomId
                            const shouldBeMember = root.selectedRoomIds.indexOf(rid) >= 0
                            root.appController.toggleRoomInFolder(root.editingFolderId, rid, shouldBeMember)
                        }
                    } else {
                        root.appController.createFolder(nameField.text.trim(), root.selectedEmoji, root.selectedRoomIds)
                    }
                    root.close()
                }
            }
        }
    }
}
