import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Alkemio Clarity 3-column Desktop Shell (Clarity §2.4, §3.4, §3.5, §3.8, §6.2):
// [64px Rail] | [Resizable 280-360px Sidebar] | [Flexible Canvas (680px text measure)] | [Optional 300-420px Inspector]
Item {
    id: root

    property var appController: null

    readonly property bool inspectorOpen: appController && appController.inspectorMode.length > 0

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // 1. Left Mode Rail (64 px, MVP shows Chats + theme toggle + own avatar; ready for Spaces/Activity/Calendar)
        Rectangle {
            Layout.preferredWidth: Clarity.railWidth
            Layout.fillHeight: true
            color: Clarity.surfaceRail

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: Clarity.s12
                anchors.bottomMargin: Clarity.s12
                spacing: Clarity.s12

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 34
                    Layout.preferredHeight: 34
                    radius: Clarity.r10
                    color: "#FFFFFF"
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: Clarity.separator

                    Image {
                        anchors.centerIn: parent
                        width: 26
                        height: 26
                        source: "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"
                        sourceSize.width: 52
                        sourceSize.height: 52
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                    }
                }

                // Chats section active pill with unified unread badge
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44

                    ClarityButton {
                        anchors.fill: parent
                        variant: "icon"
                        active: true
                        cornerRadius: Clarity.r10
                        iconName: "message-square"
                        accessibleLabel: Strings.navChats
                    }

                    ClarityBadge {
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.topMargin: -2
                        anchors.rightMargin: -2
                        count: root.appController ? root.appController.rooms.totalUnreadMessages : 0
                    }
                }

                Item { Layout.fillHeight: true }

                // Quick theme toggle (P1 per Clarity §7.2 for Linux desktop parity)
                ClarityButton {
                    Layout.alignment: Qt.AlignHCenter
                    variant: "icon"
                    iconName: Clarity.darkMode ? "sun" : "moon"
                    accessibleLabel: Clarity.darkMode ? "Switch to Light Mode" : "Switch to Dark Mode"
                    onClicked: {
                        if (root.appController) {
                            root.appController.themePreference = Clarity.darkMode ? "light" : "dark"
                        }
                    }
                }

                ClarityAvatar {
                    Layout.alignment: Qt.AlignHCenter
                    monogram: "AM"
                    colorIndex: 0
                    size: Clarity.avatarCompact
                    online: true
                    ringColor: Clarity.surfaceRail
                }
            }

            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Clarity.hairline(Screen.devicePixelRatio)
                color: Clarity.separator
            }
        }

        // 2-4. Resizable SplitView (Sidebar | Active Canvas | Optional Inspector)
        SplitView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            orientation: Qt.Horizontal

            handle: Rectangle {
                implicitWidth: 1
                color: Clarity.separator
            }

            // 2. Contextual Sidebar (280-360 px, default 300 px)
            Rectangle {
                SplitView.minimumWidth: Clarity.sidebarMinWidth
                SplitView.preferredWidth: Clarity.sidebarDefaultWidth
                SplitView.maximumWidth: Clarity.sidebarMaxWidth
                SplitView.fillHeight: true
                color: Clarity.surfaceSidebar

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    // Slim connection strip shown ONLY when not connected (Clarity §3.4)
                    Rectangle {
                        visible: root.appController && root.appController.syncBannerText.length > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 28
                        color: Clarity.warning

                        Text {
                            anchors.centerIn: parent
                            text: root.appController ? root.appController.syncBannerText : ""
                            color: "#FFFFFF"
                            font.pixelSize: Clarity.fontSecondarySize
                            font.weight: Font.Medium
                        }
                    }

                    // 52 px Sidebar Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Clarity.s16
                            anchors.rightMargin: Clarity.s12
                            spacing: Clarity.s8

                            Text {
                                Layout.fillWidth: true
                                text: Strings.navChats
                                color: Clarity.textPrimary
                                font.pixelSize: Clarity.fontTitleSize
                                font.weight: Font.DemiBold
                            }

                            ClarityButton {
                                variant: "icon"
                                iconName: "square-pen"
                                accessibleLabel: Strings.chatListNewChat
                            }
                        }
                    }

                    // Search field (30 px height, radius 10)
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 38
                        Layout.leftMargin: Clarity.s12
                        Layout.rightMargin: Clarity.s12

                        TextField {
                            id: chatSearchField
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            height: 30
                            placeholderText: Strings.chatListSearchPlaceholder
                            color: Clarity.textPrimary
                            placeholderTextColor: Clarity.textTertiary
                            font.pixelSize: Clarity.fontBodySmallSize
                            leftPadding: Clarity.s12
                            rightPadding: 44
                            onTextChanged: {
                                if (root.appController) root.appController.rooms.searchQuery = text
                            }

                            background: Rectangle {
                                radius: Clarity.r10
                                color: Clarity.surfaceRaised
                                border.width: chatSearchField.activeFocus ? 1.5 : 0
                                border.color: Clarity.accent
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.rightMargin: Clarity.s8
                                anchors.verticalCenter: parent.verticalCenter
                                visible: chatSearchField.text.length === 0
                                text: Commands.quickSwitcher
                                color: Clarity.textTertiary
                                font.pixelSize: Clarity.fontCaptionSize
                            }
                        }
                    }

                    // Unified quiet Folder Strip (34 px height, Clarity §6.2)
                    Flickable {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        contentWidth: folderRow.implicitWidth + Clarity.s24
                        clip: true

                        Row {
                            id: folderRow
                            anchors.verticalCenter: parent.verticalCenter
                            x: Clarity.s12
                            spacing: Clarity.s4

                            Repeater {
                                model: [
                                    { key: "all", label: Strings.filterAll, count: 0 },
                                    { key: "unread", label: Strings.filterUnread, count: root.appController ? root.appController.rooms.totalUnreadChats : 0 },
                                    { key: "people", label: Strings.filterPeople, count: 0 },
                                    { key: "groups", label: Strings.filterGroups, count: 0 }
                                ]

                                ClarityPill {
                                    text: modelData.label
                                    badgeCount: modelData.count
                                    selected: root.appController && root.appController.rooms.filter === modelData.key
                                    onClicked: {
                                        if (root.appController) root.appController.rooms.filter = modelData.key
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                        color: Clarity.separator
                    }

                    // Chat List (60 px rows, 44 px avatar, surfaceSelected without color inversion)
                    ListView {
                        id: chatListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        topMargin: Clarity.s4
                        bottomMargin: Clarity.s8
                        model: root.appController ? root.appController.rooms : null

                        delegate: Item {
                            id: chatRowDelegate
                            required property string roomId
                            required property string title
                            required property string avatarMxc
                            required property string avatarMonogram
                            required property int avatarColorIndex
                            required property int unreadCount
                            required property int highlightCount
                            required property string preview
                            required property string timestampText
                            required property bool isPinned
                            required property bool isMuted
                            required property bool isMarkedUnread
                            required property string draftText
                            required property bool isTyping
                            required property bool isOnline
                            required property bool hasActiveCall

                            readonly property bool isSelected: root.appController && root.appController.selectedRoomId === roomId

                            width: ListView.view.width
                            height: 60

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: Clarity.s8
                                anchors.rightMargin: Clarity.s8
                                anchors.topMargin: 1
                                anchors.bottomMargin: 1
                                radius: Clarity.r10
                                color: chatRowDelegate.isSelected
                                       ? Clarity.surfaceSelected
                                       : (rowMouse.containsMouse ? Clarity.surfaceHover : "transparent")

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Clarity.s8
                                    anchors.rightMargin: Clarity.s12
                                    spacing: Clarity.s12

                                    ClarityAvatar {
                                        mxcUri: chatRowDelegate.avatarMxc
                                        monogram: chatRowDelegate.avatarMonogram
                                        colorIndex: chatRowDelegate.avatarColorIndex
                                        size: Clarity.avatarList
                                        online: chatRowDelegate.isOnline
                                        ringColor: Clarity.surfaceSidebar
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: Clarity.s2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Clarity.s4

                                            Text {
                                                Layout.fillWidth: true
                                                text: chatRowDelegate.title
                                                color: Clarity.textPrimary
                                                font.pixelSize: Clarity.fontRowTitleSize
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                            }

                                            ClarityIcon {
                                                visible: chatRowDelegate.isMuted
                                                name: "bell-off"
                                                size: 12
                                                color: Clarity.textTertiary
                                            }

                                            Text {
                                                text: chatRowDelegate.timestampText
                                                color: Clarity.textTertiary
                                                font.pixelSize: Clarity.fontCaptionSize
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Clarity.s8

                                            Text {
                                                Layout.fillWidth: true
                                                text: {
                                                    if (chatRowDelegate.hasActiveCall) return Strings.chatListInCall
                                                    if (chatRowDelegate.isTyping) return Strings.chatListTyping
                                                    if (chatRowDelegate.draftText.length > 0) {
                                                        return Strings.chatListDraftPrefix + " " + chatRowDelegate.draftText
                                                    }
                                                    return chatRowDelegate.preview
                                                }
                                                color: {
                                                    if (chatRowDelegate.hasActiveCall) return Clarity.success
                                                    if (chatRowDelegate.isTyping) return Clarity.accent
                                                    if (chatRowDelegate.draftText.length > 0) return Clarity.danger
                                                    if (chatRowDelegate.unreadCount > 0 && !chatRowDelegate.isMuted) return Clarity.textPrimary
                                                    return Clarity.textSecondary
                                                }
                                                font.pixelSize: Clarity.fontSecondarySize
                                                elide: Text.ElideRight
                                            }

                                            ClarityBadge {
                                                visible: chatRowDelegate.highlightCount > 0
                                                customText: "@"
                                            }

                                            ClarityBadge {
                                                count: chatRowDelegate.unreadCount
                                                muted: chatRowDelegate.isMuted
                                                dotOnly: chatRowDelegate.unreadCount === 0 && chatRowDelegate.isMarkedUnread
                                            }

                                            ClarityIcon {
                                                visible: chatRowDelegate.isPinned && chatRowDelegate.unreadCount === 0 && !chatRowDelegate.isMarkedUnread
                                                name: "pin"
                                                size: 12
                                                color: Clarity.textTertiary
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    id: rowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: {
                                        if (root.appController) root.appController.selectRoom(chatRowDelegate.roomId)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 3. Active Chat Canvas (Flexible, 680 px reading measure)
            Rectangle {
                SplitView.fillWidth: true
                SplitView.minimumWidth: 420
                SplitView.fillHeight: true
                color: Clarity.surfaceCanvas

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    // 52 px Chat Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Clarity.s16
                            anchors.rightMargin: Clarity.s12
                            spacing: Clarity.s12

                            ClarityAvatar {
                                monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                                colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                                size: Clarity.avatarMessage
                                online: root.appController ? root.appController.selectedRoomIsOnline : false
                                ringColor: Clarity.surfaceCanvas
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1

                                Text {
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomTitle : ""
                                    color: Clarity.textPrimary
                                    font.pixelSize: Clarity.fontTitleSize
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                Text {
                                    visible: text.length > 0
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomSubtitle : ""
                                    color: Clarity.textSecondary
                                    font.pixelSize: Clarity.fontSecondarySize
                                    elide: Text.ElideRight
                                }
                            }

                            // Hide call icons while a live call banner is visible or in AI chats (Clarity §3.5 & §3.10)
                            ClarityButton {
                                visible: root.appController && !root.appController.selectedRoomIsAi && !root.appController.selectedRoomHasActiveCall
                                variant: "icon"
                                iconName: "phone"
                                accessibleLabel: Strings.headerVoiceCall
                            }

                            ClarityButton {
                                visible: root.appController && !root.appController.selectedRoomIsAi && !root.appController.selectedRoomHasActiveCall
                                variant: "icon"
                                iconName: "video"
                                accessibleLabel: Strings.headerVideoCall
                            }

                            ClarityButton {
                                variant: "icon"
                                iconName: "search"
                                active: root.appController && root.appController.inspectorMode === "search"
                                accessibleLabel: Strings.headerSearchInChat
                                onClicked: if (root.appController) root.appController.toggleInspector("search")
                            }

                            ClarityButton {
                                variant: "icon"
                                iconName: "info"
                                active: root.appController && root.appController.inspectorMode === "info"
                                accessibleLabel: Strings.headerChatInfo
                                onClicked: if (root.appController) root.appController.toggleInspector("info")
                            }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: Clarity.separator
                        }
                    }

                    // Calm 36 px Active Call Strip (10% success tint, Clarity §3.5)
                    Rectangle {
                        visible: root.appController && root.appController.selectedRoomHasActiveCall
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        color: Qt.rgba(Clarity.success.r, Clarity.success.g, Clarity.success.b, 0.10)

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Clarity.s16
                            anchors.rightMargin: Clarity.s16
                            spacing: Clarity.s12

                            ClarityIcon {
                                name: "phone"
                                size: 14
                                color: Clarity.success
                            }

                            Text {
                                Layout.fillWidth: true
                                text: root.appController ? root.appController.selectedRoomCallSummary : ""
                                color: Clarity.textPrimary
                                font.pixelSize: Clarity.fontBodySmallSize
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            ClarityButton {
                                variant: "secondary"
                                implicitHeight: 26
                                text: "Join"
                            }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: Clarity.separator
                        }
                    }

                    // Virtualised Flat-Grouped Timeline (680 px reading measure) + timeline-level HoverToolbar
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        ListView {
                            id: timelineListView
                            anchors.fill: parent
                            clip: true
                            topMargin: Clarity.s12
                            bottomMargin: Clarity.s16
                            model: root.appController ? root.appController.timeline : null
                            onContentYChanged: timelineHoverToolbar.hideImmediately()

                        delegate: Item {
                            id: msgDelegate
                            required property string messageId
                            required property string senderName
                            required property string senderAvatarMxc
                            required property string senderAvatarMonogram
                            required property int senderAvatarColorIndex
                            required property string timeText
                            required property string bodyPlain
                            required property bool isEdited
                            required property bool mentionsMe
                            required property int threadReplyCount
                            required property var reactions
                            required property bool isGroupStart
                            required property bool showDateSeparator
                            required property string dateLabel
                            required property bool showUnreadDivider

                            width: ListView.view.width
                            implicitHeight: msgCol.implicitHeight
                            height: implicitHeight

                            Column {
                                id: msgCol
                                width: parent.width

                                // Date pill separator
                                Item {
                                    visible: msgDelegate.showDateSeparator
                                    width: parent.width
                                    height: 32

                                    Rectangle {
                                        anchors.centerIn: parent
                                        radius: height / 2
                                        color: Clarity.surfaceRaised
                                        implicitHeight: 22
                                        implicitWidth: dateTxt.implicitWidth + Clarity.s16

                                        Text {
                                            id: dateTxt
                                            anchors.centerIn: parent
                                            text: msgDelegate.dateLabel
                                            color: Clarity.textSecondary
                                            font.pixelSize: Clarity.fontCaptionSize
                                            font.weight: Font.Medium
                                        }
                                    }
                                }

                                // Unread divider (hairline + right-aligned "New messages", Clarity §3.5)
                                Item {
                                    visible: msgDelegate.showUnreadDivider
                                    width: parent.width
                                    height: 24

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: Clarity.rowGutter
                                        anchors.rightMargin: Clarity.rowGutter
                                        spacing: Clarity.s8

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                            color: Clarity.accent
                                        }

                                        Text {
                                            text: Strings.timelineNewMessages
                                            color: Clarity.accent
                                            font.pixelSize: Clarity.fontCaptionSize
                                            font.weight: Font.Medium
                                        }
                                    }
                                }

                                // Full-bleed flat message band
                                Rectangle {
                                    width: parent.width
                                    implicitHeight: rowBody.implicitHeight + (msgDelegate.isGroupStart ? Clarity.s12 : Clarity.s2) + Clarity.s4
                                    height: implicitHeight
                                    color: msgDelegate.mentionsMe
                                           ? Qt.rgba(Clarity.accent.r, Clarity.accent.g, Clarity.accent.b, 0.08)
                                           : (msgHover.hovered ? Clarity.surfaceHover : "transparent")

                                    HoverHandler {
                                        id: msgHover
                                        onHoveredChanged: {
                                            if (hovered) {
                                                const pt = parent.mapToItem(timelineListView, 0, 0)
                                                timelineHoverToolbar.requestShow(msgDelegate.messageId, pt.y)
                                            } else {
                                                timelineHoverToolbar.requestHide()
                                            }
                                        }
                                    }

                                    // 2 px leading accent bar for mentions
                                    Rectangle {
                                        visible: msgDelegate.mentionsMe
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        width: 2
                                        color: Clarity.accent
                                    }

                                    Row {
                                        id: rowBody
                                        x: Clarity.rowGutter
                                        y: msgDelegate.isGroupStart ? Clarity.s12 : Clarity.s2
                                        width: Math.min(parent.width - Clarity.rowGutter * 2, Clarity.textMeasure + Clarity.avatarMessage + Clarity.s12)
                                        spacing: Clarity.s12

                                        // 36 px avatar gutter (shows avatar on group start, hover timestamp on continuations)
                                        Item {
                                            width: Clarity.avatarMessage
                                            height: msgDelegate.isGroupStart ? Clarity.avatarMessage : Clarity.fontBodyLineHeight

                                            ClarityAvatar {
                                                visible: msgDelegate.isGroupStart
                                                anchors.top: parent.top
                                                mxcUri: msgDelegate.senderAvatarMxc
                                                monogram: msgDelegate.senderAvatarMonogram
                                                colorIndex: msgDelegate.senderAvatarColorIndex
                                                size: Clarity.avatarMessage
                                                ringColor: Clarity.surfaceCanvas
                                            }

                                            Text {
                                                visible: !msgDelegate.isGroupStart && msgHover.hovered
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: msgDelegate.timeText
                                                color: Clarity.textTertiary
                                                font.pixelSize: Clarity.fontCaptionSize
                                            }
                                        }

                                        // Content column capped at 680 px measure
                                        Column {
                                            width: Math.min(parent.width - Clarity.avatarMessage - Clarity.s12, Clarity.textMeasure)
                                            spacing: Clarity.s4

                                            // Sender header on group start
                                            Row {
                                                visible: msgDelegate.isGroupStart
                                                spacing: Clarity.s8

                                                Text {
                                                    text: msgDelegate.senderName
                                                    color: Clarity.textPrimary
                                                    font.pixelSize: Clarity.fontRowTitleSize
                                                    font.weight: Font.DemiBold
                                                }

                                                Text {
                                                    anchors.baseline: parent.children[0].baseline
                                                    text: msgDelegate.timeText
                                                    color: Clarity.textSecondary
                                                    font.pixelSize: Clarity.fontCaptionSize
                                                }
                                            }

                                            // Body text + inline "(edited)"
                                            Text {
                                                width: parent.width
                                                text: msgDelegate.isEdited
                                                      ? (msgDelegate.bodyPlain + " " + Strings.timelineEdited)
                                                      : msgDelegate.bodyPlain
                                                color: Clarity.textPrimary
                                                font.pixelSize: Clarity.fontBodySize
                                                lineHeight: Clarity.fontBodyLineHeight
                                                lineHeightMode: Text.FixedHeight
                                                wrapMode: Text.Wrap
                                            }

                                            // Wrapping reaction pills (Clarity §3.6 — Flow never squishes emoji & count)
                                            Flow {
                                                visible: msgDelegate.reactions && msgDelegate.reactions.length > 0
                                                width: parent.width
                                                spacing: Clarity.s4

                                                Repeater {
                                                    model: msgDelegate.reactions

                                                    ClarityPill {
                                                        id: reactionPillBtn
                                                        emoji: modelData.key
                                                        badgeCount: modelData.count
                                                        ownReaction: modelData.reactedByMe
                                                        onClicked: {
                                                            if (root.appController) {
                                                                root.appController.toggleReaction(msgDelegate.messageId, modelData.key)
                                                            }
                                                        }

                                                        TapHandler {
                                                            acceptedButtons: Qt.RightButton
                                                            onTapped: {
                                                                const allItems = []
                                                                const rxList = msgDelegate.reactions || []
                                                                for (let i = 0; i < rxList.length; ++i) {
                                                                    const names = rxList[i].sampleNames || []
                                                                    for (let j = 0; j < names.length; ++j) {
                                                                        allItems.push({
                                                                            emoji: rxList[i].key,
                                                                            displayName: names[j],
                                                                            isSelf: names[j] === "You",
                                                                            monogram: names[j].slice(0, 2).toUpperCase(),
                                                                            colorIndex: (i + j) % 8
                                                                        })
                                                                    }
                                                                }
                                                                reactorFlyout.openForPill(reactionPillBtn, allItems, modelData.key)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        }

                        HoverToolbar {
                            id: timelineHoverToolbar
                            onReactionPicked: (messageId, emoji) => {
                                if (root.appController) root.appController.toggleReaction(messageId, emoji)
                            }
                        }

                        ReactorFlyout {
                            id: reactorFlyout
                        }
                    }

                    // Unified ComposerBar (Clarity §3.8: hairline top, radius-14 raised field, symmetric 12 px insets)
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(60, composerRow.implicitHeight + Clarity.s24)
                        color: Clarity.surfaceCanvas

                        Rectangle {
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: Clarity.separator
                        }

                        RowLayout {
                            id: composerRow
                            anchors.fill: parent
                            anchors.margins: Clarity.s12
                            spacing: Clarity.s8

                            ClarityButton {
                                variant: "icon"
                                iconName: "plus"
                                accessibleLabel: "Attach"
                            }

                            TextField {
                                id: composerInput
                                Layout.fillWidth: true
                                Layout.minimumHeight: 36
                                placeholderText: root.appController && root.appController.selectedRoomTitle.length > 0
                                                 ? Strings.format(Strings.composerPlaceholderChat, { name: root.appController.selectedRoomTitle })
                                                 : Strings.composerPlaceholderChat
                                color: Clarity.textPrimary
                                placeholderTextColor: Clarity.textTertiary
                                font.pixelSize: Clarity.fontBodySize
                                leftPadding: Clarity.s12
                                rightPadding: Clarity.s12

                                background: Rectangle {
                                    radius: Clarity.r14
                                    color: Clarity.surfaceRaised
                                    border.width: composerInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: composerInput.activeFocus ? Clarity.accent : Clarity.separator
                                }

                                onAccepted: sendBtn.clicked()
                            }

                            ClarityButton {
                                id: sendBtn
                                variant: "primary"
                                implicitWidth: 32
                                implicitHeight: 32
                                cornerRadius: 16
                                enabled: composerInput.text.trim().length > 0
                                iconName: "send"
                                accessibleLabel: "Send"
                                onClicked: {
                                    if (root.appController && composerInput.text.trim().length > 0) {
                                        root.appController.sendMessage(composerInput.text)
                                        composerInput.clear()
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 4. Optional Collapsible Trailing Inspector (300-420 px, default 340 px)
            Rectangle {
                visible: root.inspectorOpen
                SplitView.minimumWidth: Clarity.inspectorMinWidth
                SplitView.preferredWidth: Clarity.inspectorDefaultWidth
                SplitView.maximumWidth: Clarity.inspectorMaxWidth
                SplitView.fillHeight: true
                color: Clarity.surfaceSidebar

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Clarity.s16
                            anchors.rightMargin: Clarity.s12

                            Text {
                                Layout.fillWidth: true
                                text: root.appController && root.appController.inspectorMode === "search"
                                      ? Strings.inspectorSearch
                                      : Strings.inspectorChatInfo
                                color: Clarity.textPrimary
                                font.pixelSize: Clarity.fontTitleSize
                                font.weight: Font.DemiBold
                            }

                            ClarityButton {
                                variant: "icon"
                                iconName: "x"
                                accessibleLabel: Strings.inspectorClose
                                onClicked: if (root.appController) root.appController.setInspectorMode("")
                            }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: Clarity.separator
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: Clarity.s16
                        spacing: Clarity.s16

                        ClarityAvatar {
                            Layout.alignment: Qt.AlignHCenter
                            monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                            colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                            size: Clarity.avatarInfo
                            ringColor: Clarity.surfaceSidebar
                        }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: root.appController ? root.appController.selectedRoomTitle : ""
                            color: Clarity.textPrimary
                            font.pixelSize: Clarity.fontTitleSize
                            font.weight: Font.DemiBold
                        }

                        Text {
                            visible: root.appController && root.appController.members.count > 0
                            text: Strings.inspectorPeople + " (" + (root.appController ? root.appController.members.count : 0) + ")"
                            color: Clarity.textSecondary
                            font.pixelSize: Clarity.fontCaptionSize
                            font.weight: Font.Medium
                        }

                        ListView {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            model: root.appController ? root.appController.members : null

                            delegate: Item {
                                required property string displayName
                                required property string avatarMonogram
                                required property int avatarColorIndex
                                required property string roleLabel
                                required property bool isOnline

                                width: ListView.view.width
                                height: 40

                                RowLayout {
                                    anchors.fill: parent
                                    spacing: Clarity.s8

                                    ClarityAvatar {
                                        monogram: avatarMonogram
                                        colorIndex: avatarColorIndex
                                        size: Clarity.avatarCompact
                                        online: isOnline
                                        ringColor: Clarity.surfaceSidebar
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: displayName
                                        color: Clarity.textPrimary
                                        font.pixelSize: Clarity.fontBodySmallSize
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: roleLabel.length > 0
                                        text: roleLabel
                                        color: Clarity.textTertiary
                                        font.pixelSize: Clarity.fontCaptionSize
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
