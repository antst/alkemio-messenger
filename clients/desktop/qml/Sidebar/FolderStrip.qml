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

    // Horizontal drag-and-drop reorder state across ALL folder chips (built-in + custom)
    property int dragFromIndex: -1
    property int dragTargetIndex: -1
    property real dragIndicatorX: -1

    function computeDropIndexForContentX(contentXPos) {
        const count = folderRepeater.count
        if (count <= 1) return 0
        for (let i = 0; i < count; ++i) {
            const item = folderRepeater.itemAt(i)
            if (!item) continue
            const mid = item.x + item.width * 0.5
            if (contentXPos < mid) return i
        }
        return count - 1
    }

    function updateDropIndicator(fromIdx, targetIdx) {
        const count = folderRepeater.count
        if (targetIdx < 0 || count === 0) {
            dragIndicatorX = -1
            return
        }
        if (targetIdx >= count) {
            const last = folderRepeater.itemAt(count - 1)
            dragIndicatorX = last ? (last.x + last.width + 1) : -1
            return
        }
        const item = folderRepeater.itemAt(targetIdx)
        if (!item) {
            dragIndicatorX = -1
            return
        }
        dragIndicatorX = (fromIdx >= 0 && targetIdx > fromIdx)
            ? (item.x + item.width + 1)
            : (item.x - 2)
    }

    function commitFolderDragReorder(fromIdx, toIdx) {
        if (!root.appController || !root.appController.folders || fromIdx < 0 || toIdx < 0 || fromIdx === toIdx) {
            return
        }
        const f = root.appController.folders
        const ids = (typeof f.orderedFolderIds === "function")
            ? f.orderedFolderIds()
            : (Array.isArray(f) ? f.map(item => item.folderId) : [])
        if (!ids || fromIdx >= ids.length || toIdx >= ids.length) {
            return
        }
        const copy = ids.slice()
        const moved = copy.splice(fromIdx, 1)[0]
        copy.splice(toIdx, 0, moved)
        root.appController.reorderChatFolders(copy)
    }

    function scrollToEnd() {
        stripFlick.contentX = Math.max(0, stripFlick.contentWidth - stripFlick.width)
    }

    // Smoothly translates vertical mouse wheel (angleDelta.y) into horizontal folder strip scroll
    // while preserving native horizontal trackpad scrolling (angleDelta.x).
    function scrollByWheelDelta(deltaX, deltaY) {
        const maxX = Math.max(0, stripFlick.contentWidth - stripFlick.width)
        if (maxX <= 0) return
        const rawDelta = Math.abs(deltaY) > Math.abs(deltaX) ? deltaY : deltaX
        const step = -(rawDelta / 120.0) * 64.0
        stripFlick.contentX = Math.max(0, Math.min(maxX, stripFlick.contentX + step))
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
                objectName: "folderStripFlickable"
                anchors.fill: parent
                contentWidth: folderRow.implicitWidth + ClarityTokens.space_s16
                contentHeight: height
                clip: true
                flickableDirection: Flickable.HorizontalFlick
                interactive: root.dragFromIndex < 0

                WheelHandler {
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: (event) => {
                        if (stripFlick.contentWidth > stripFlick.width) {
                            root.scrollByWheelDelta(event.angleDelta.x, event.angleDelta.y)
                            event.accepted = true
                        }
                    }
                }

                Row {
                    id: folderRow
                    x: ClarityTokens.space_s12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: ClarityTokens.space_s2

                    Repeater {
                        id: folderRepeater
                        model: root.appController ? root.appController.folders : null

                        Item {
                            id: folderChipWrap
                            required property int index
                            required property string folderId
                            required property string kind
                            required property string title
                            required property string iconEmoji
                            required property bool isCustom
                            required property bool showsUnreadCount
                            required property int unreadChatCount
                            required property int mutedUnreadChatCount

                            readonly property bool isDraggingThis: root.dragFromIndex === index
                            property bool dragArmed: false
                            property bool dragMoved: false
                            property real pressLocalX: 0

                            objectName: "folderChip_" + folderId
                            implicitWidth: folderChip.implicitWidth
                            implicitHeight: folderChip.implicitHeight
                            width: implicitWidth
                            height: implicitHeight
                            opacity: isDraggingThis ? 0.72 : 1.0
                            scale: isDraggingThis ? 1.04 : 1.0

                            ClarityPill {
                                id: folderChip
                                anchors.fill: parent
                                text: folderChipWrap.title
                                emoji: folderChipWrap.iconEmoji
                                selected: root.selectedFolderId === folderChipWrap.folderId
                                // "All" carries no badge (rail already shows total); built-ins & custom show unread counts.
                                badgeCount: (folderChipWrap.kind === "all" || !folderChipWrap.showsUnreadCount)
                                            ? 0
                                            : (folderChipWrap.unreadChatCount > 0
                                                   ? folderChipWrap.unreadChatCount
                                                   : folderChipWrap.mutedUnreadChatCount)
                                mutedBadge: folderChipWrap.unreadChatCount === 0 && folderChipWrap.mutedUnreadChatCount > 0
                                accessibleLabel: folderChipWrap.title + (badgeCount > 0 ? (" " + badgeCount) : "")

                                // Keyboard Space/Enter activation (mouse press/hold/drag handled by sibling `chipMouse`)
                                onClicked: {
                                    if (root.dragFromIndex === -1 && root.appController) {
                                        root.appController.selectFolder(folderChipWrap.folderId)
                                    }
                                }
                            }

                            Timer {
                                id: longPressTimer
                                interval: 240
                                repeat: false
                                onTriggered: {
                                    if (chipMouse.pressed) {
                                        folderChipWrap.dragArmed = true
                                        root.dragFromIndex = folderChipWrap.index
                                        root.dragTargetIndex = folderChipWrap.index
                                        root.updateDropIndicator(folderChipWrap.index, folderChipWrap.index)
                                    }
                                }
                            }

                            // Sibling overlay above `ClarityPill` (`AbstractButton`) so ALL folders (built-in + custom)
                            // reliably support normal click, right-click menu, quick drag (>= 8 px), AND
                            // long-mouse-press (>= 240 ms) + drag without `AbstractButton` or `Flickable` stealing the grab.
                            MouseArea {
                                id: chipMouse
                                objectName: "folderChipMouse_" + folderChipWrap.folderId
                                anchors.fill: parent
                                z: 2
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: (folderChipWrap.dragArmed || folderChipWrap.dragMoved)
                                             ? Qt.ClosedHandCursor
                                             : Qt.PointingHandCursor
                                preventStealing: folderChipWrap.dragArmed || folderChipWrap.dragMoved

                                onPressed: (mouse) => {
                                    if (mouse.button === Qt.RightButton) {
                                        chipMenu.targetFolderId = folderChipWrap.folderId
                                        chipMenu.targetIsCustom = folderChipWrap.isCustom
                                        chipMenu.targetTitle = folderChipWrap.title
                                        chipMenu.openAnchoredTo(folderChipWrap)
                                        mouse.accepted = true
                                        return
                                    }
                                    folderChipWrap.pressLocalX = mouse.x
                                    folderChipWrap.dragArmed = false
                                    folderChipWrap.dragMoved = false
                                    longPressTimer.restart()
                                }

                                onPositionChanged: (mouse) => {
                                    if (!(mouse.buttons & Qt.LeftButton)) return
                                    if (!folderChipWrap.dragArmed && !folderChipWrap.dragMoved) {
                                        if (Math.abs(mouse.x - folderChipWrap.pressLocalX) >= 8) {
                                            longPressTimer.stop()
                                            folderChipWrap.dragMoved = true
                                            root.dragFromIndex = folderChipWrap.index
                                            root.dragTargetIndex = folderChipWrap.index
                                        } else {
                                            return
                                        }
                                    } else {
                                        folderChipWrap.dragMoved = true
                                    }
                                    const pt = folderChipWrap.mapToItem(folderRow, mouse.x, 0)
                                    const nextTarget = root.computeDropIndexForContentX(pt.x)
                                    root.dragTargetIndex = nextTarget
                                    root.updateDropIndicator(root.dragFromIndex, nextTarget)
                                }

                                onReleased: (mouse) => {
                                    if (mouse.button === Qt.RightButton) return
                                    longPressTimer.stop()
                                    const wasDragging = folderChipWrap.dragMoved
                                    const wasArmed = folderChipWrap.dragArmed
                                    const fromIdx = root.dragFromIndex
                                    const toIdx = root.dragTargetIndex
                                    folderChipWrap.dragArmed = false
                                    folderChipWrap.dragMoved = false
                                    root.dragFromIndex = -1
                                    root.dragTargetIndex = -1
                                    root.dragIndicatorX = -1

                                    if (wasDragging) {
                                        if (fromIdx >= 0 && toIdx >= 0 && fromIdx !== toIdx) {
                                            root.commitFolderDragReorder(fromIdx, toIdx)
                                        }
                                    } else if (!wasArmed) {
                                        if (root.appController) {
                                            root.appController.selectFolder(folderChipWrap.folderId)
                                        }
                                    }
                                }

                                onCanceled: {
                                    longPressTimer.stop()
                                    folderChipWrap.dragArmed = false
                                    folderChipWrap.dragMoved = false
                                    if (root.dragFromIndex === folderChipWrap.index) {
                                        root.dragFromIndex = -1
                                        root.dragTargetIndex = -1
                                        root.dragIndicatorX = -1
                                    }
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

            // Crisp 2 px accent drop-target bar while dragging a folder chip
            Rectangle {
                objectName: "folderStripDropIndicator"
                visible: root.dragFromIndex >= 0 && root.dragIndicatorX >= 0
                x: folderRow.x + root.dragIndicatorX
                anchors.verticalCenter: parent.verticalCenter
                width: 2
                height: 22
                radius: 1
                color: ClarityTokens.accent
                z: 15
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
