import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Alkemio Clarity 3-column Desktop Shell backed 100% by canonical ClarityTokens/Strings/Commands/Icons.
Item {
    id: root

    property var appController: null

    signal openLightboxRequested(var items, int startIndex)

    function showVisualQaReactorAndHover() {
        qaShowcaseTimer.start()
    }

    Timer {
        id: qaShowcaseTimer
        interval: 60
        repeat: false
        onTriggered: {
            timelineHoverToolbar.targetMessageId = "msg-maya-2"
            timelineHoverToolbar.anchorRowY = 124
            timelineHoverToolbar.active = true
            reactorFlyout.openForPill(timelineListView, [
                { emoji: "🎉", displayName: "Maya Lin", isSelf: false, monogram: "ML", colorIndex: 1 },
                { emoji: "🎉", displayName: "Liam Patel", isSelf: false, monogram: "LP", colorIndex: 2 },
                { emoji: "🎉", displayName: "Noah Kim", isSelf: false, monogram: "NK", colorIndex: 4 },
                { emoji: "🔥", displayName: "You", isSelf: true, monogram: "AM", colorIndex: 0 }
            ], "all")
            // Position cleanly 8 px below the 3rd message's reaction pills for Visual QA inspection
            reactorFlyout.x = 420
            reactorFlyout.y = 326
        }
    }

    readonly property bool inspectorOpen: appController && appController.inspectorMode.length > 0

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // 1. Left Mode Rail (64 px)
        Rectangle {
            Layout.preferredWidth: ClarityTokens.layout_railWidth
            Layout.fillHeight: true
            color: ClarityTokens.surfaceRail

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: ClarityTokens.space_s12
                anchors.bottomMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s12

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 34
                    Layout.preferredHeight: 34
                    radius: ClarityTokens.radius_r10
                    color: "#FFFFFF"
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator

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
                        cornerRadius: ClarityTokens.radius_r10
                        iconSource: ClarityIcons.navChats
                        accessibleLabel: ClarityStrings.navChats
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

                ClarityButton {
                    Layout.alignment: Qt.AlignHCenter
                    variant: "icon"
                    iconSource: ClarityIcons.navSettings
                    accessibleLabel: ClarityStrings.navSettings
                    onClicked: {
                        if (root.appController) {
                            root.appController.themePreference = ClarityTokens.dark ? "light" : "dark"
                        }
                    }
                }

                ClarityAvatar {
                    Layout.alignment: Qt.AlignHCenter
                    monogram: "AM"
                    colorIndex: 0
                    size: ClarityTokens.avatar_compact
                    online: true
                    ringColor: ClarityTokens.surfaceRail
                }
            }

            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // 2-4. Resizable SplitView (Sidebar | Active Canvas | Optional Inspector)
        SplitView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            orientation: Qt.Horizontal

            handle: Rectangle {
                implicitWidth: 1
                color: ClarityTokens.separator
            }

            // 2. Contextual Sidebar (280-360 px, default 300 px)
            Rectangle {
                SplitView.minimumWidth: ClarityTokens.layout_sidebarMinWidth
                SplitView.preferredWidth: ClarityTokens.layout_sidebarDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_sidebarMaxWidth
                SplitView.fillHeight: true
                color: ClarityTokens.surfaceSidebar

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Rectangle {
                        visible: root.appController && root.appController.syncBannerText.length > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 28
                        color: ClarityTokens.warning

                        Text {
                            anchors.centerIn: parent
                            text: root.appController ? root.appController.syncBannerText : ""
                            color: "#FFFFFF"
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            font.weight: Font.Medium
                        }
                    }

                    // 52 px Sidebar Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: ClarityTokens.layout_headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            Text {
                                Layout.fillWidth: true
                                text: ClarityStrings.navChats
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionNewChat
                                accessibleLabel: ClarityStrings.chatlistNewChat
                            }
                        }
                    }

                    // Search field
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 38
                        Layout.leftMargin: ClarityTokens.space_s12
                        Layout.rightMargin: ClarityTokens.space_s12

                        TextField {
                            id: chatSearchField
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            height: 30
                            placeholderText: ClarityStrings.chatlistSearchPlaceholder
                            color: ClarityTokens.textPrimary
                            placeholderTextColor: ClarityTokens.textTertiary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            leftPadding: ClarityTokens.space_s12
                            rightPadding: 44
                            onTextChanged: {
                                if (root.appController) root.appController.rooms.searchQuery = text
                            }

                            background: Rectangle {
                                radius: ClarityTokens.radius_r10
                                color: ClarityTokens.surfaceRaised
                                border.width: chatSearchField.activeFocus ? 1.5 : 0
                                border.color: ClarityTokens.accent
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.rightMargin: ClarityTokens.space_s8
                                anchors.verticalCenter: parent.verticalCenter
                                visible: chatSearchField.text.length === 0
                                text: ClarityCommands.chord_quickSwitcher
                                color: ClarityTokens.textTertiary
                                font.pixelSize: ClarityTokens.fontSize_caption
                            }
                        }
                    }

                    // Unified quiet Folder Strip
                    Flickable {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 34
                        contentWidth: folderRow.implicitWidth + ClarityTokens.space_s24
                        clip: true

                        Row {
                            id: folderRow
                            anchors.verticalCenter: parent.verticalCenter
                            x: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s4

                            Repeater {
                                model: [
                                    { key: "all", label: ClarityStrings.filterAll, count: 0 },
                                    { key: "unread", label: ClarityStrings.filterUnread, count: root.appController ? root.appController.rooms.totalUnreadChats : 0 },
                                    { key: "people", label: ClarityStrings.filterPeople, count: 0 },
                                    { key: "groups", label: ClarityStrings.filterGroups, count: 0 }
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
                        color: ClarityTokens.separator
                    }

                    // Chat List (60 px rows, 44 px avatar)
                    ListView {
                        id: chatListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        topMargin: ClarityTokens.space_s4
                        bottomMargin: ClarityTokens.space_s8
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
                                anchors.leftMargin: ClarityTokens.space_s8
                                anchors.rightMargin: ClarityTokens.space_s8
                                anchors.topMargin: 1
                                anchors.bottomMargin: 1
                                radius: ClarityTokens.radius_r10
                                color: chatRowDelegate.isSelected
                                       ? ClarityTokens.surfaceSelected
                                       : (rowMouse.containsMouse ? ClarityTokens.surfaceHover : "transparent")

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: ClarityTokens.space_s8
                                    anchors.rightMargin: ClarityTokens.space_s12
                                    spacing: ClarityTokens.space_s12

                                    ClarityAvatar {
                                        mxcUri: chatRowDelegate.avatarMxc
                                        monogram: chatRowDelegate.avatarMonogram
                                        colorIndex: chatRowDelegate.avatarColorIndex
                                        size: ClarityTokens.avatar_list
                                        online: chatRowDelegate.isOnline
                                        ringColor: ClarityTokens.surfaceSidebar
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: ClarityTokens.space_s2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s4

                                            Text {
                                                Layout.fillWidth: true
                                                text: chatRowDelegate.title
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_rowTitle
                                                font.weight: ClarityTokens.fontWeight_rowTitle
                                                elide: Text.ElideRight
                                            }

                                            ClarityIcon {
                                                visible: chatRowDelegate.isMuted
                                                iconUrl: ClarityIcons.actionMute
                                                size: 13
                                                color: ClarityTokens.textTertiary
                                            }

                                            Text {
                                                text: chatRowDelegate.timestampText
                                                color: ClarityTokens.textTertiary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s8

                                            Text {
                                                Layout.fillWidth: true
                                                text: {
                                                    if (chatRowDelegate.hasActiveCall) return ClarityStrings.chatlistInCall
                                                    if (chatRowDelegate.isTyping) return ClarityStrings.chatlistTyping
                                                    if (chatRowDelegate.draftText.length > 0) {
                                                        return ClarityStrings.chatlistDraftPrefix + " " + chatRowDelegate.draftText
                                                    }
                                                    return chatRowDelegate.preview
                                                }
                                                color: {
                                                    if (chatRowDelegate.hasActiveCall) return ClarityTokens.success
                                                    if (chatRowDelegate.isTyping) return ClarityTokens.accent
                                                    if (chatRowDelegate.draftText.length > 0) return ClarityTokens.danger
                                                    if (chatRowDelegate.unreadCount > 0 && !chatRowDelegate.isMuted) return ClarityTokens.textPrimary
                                                    return ClarityTokens.textSecondary
                                                }
                                                font.pixelSize: ClarityTokens.fontSize_secondary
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
                                                iconUrl: ClarityIcons.actionPin
                                                size: 13
                                                color: ClarityTokens.textTertiary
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
                color: ClarityTokens.surfaceCanvas

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    // 52 px Chat Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: ClarityTokens.layout_headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            ClarityAvatar {
                                monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                                colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                                size: ClarityTokens.avatar_message
                                online: root.appController ? root.appController.selectedRoomIsOnline : false
                                ringColor: ClarityTokens.surfaceCanvas
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1

                                Text {
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomTitle : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_title
                                    font.weight: ClarityTokens.fontWeight_title
                                    elide: Text.ElideRight
                                }

                                Text {
                                    visible: text.length > 0
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomSubtitle : ""
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    elide: Text.ElideRight
                                }
                            }

                            ClarityButton {
                                visible: root.appController && !root.appController.selectedRoomIsAi && !root.appController.selectedRoomHasActiveCall
                                variant: "icon"
                                iconSource: ClarityIcons.callPhone
                                accessibleLabel: ClarityStrings.headerVoiceCall
                            }

                            ClarityButton {
                                visible: root.appController && !root.appController.selectedRoomIsAi && !root.appController.selectedRoomHasActiveCall
                                variant: "icon"
                                iconSource: ClarityIcons.callVideo
                                accessibleLabel: ClarityStrings.headerVideoCall
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionSearch
                                active: root.appController && root.appController.inspectorMode === "search"
                                accessibleLabel: ClarityStrings.headerSearchInChat
                                onClicked: if (root.appController) root.appController.toggleInspector("search")
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.messageInfo
                                active: root.appController && root.appController.inspectorMode === "info"
                                accessibleLabel: ClarityStrings.headerChatInfo
                                onClicked: if (root.appController) root.appController.toggleInspector("info")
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

                    // Calm 36 px Active Call Strip (10% success tint)
                    Rectangle {
                        visible: root.appController && root.appController.selectedRoomHasActiveCall
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        color: Qt.rgba(ClarityTokens.success.r, ClarityTokens.success.g, ClarityTokens.success.b, 0.10)

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s16
                            spacing: ClarityTokens.space_s12

                            ClarityIcon {
                                iconUrl: ClarityIcons.callPhone
                                size: 15
                                color: ClarityTokens.success
                            }

                            Text {
                                Layout.fillWidth: true
                                text: root.appController ? root.appController.selectedRoomCallSummary : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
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
                            color: ClarityTokens.separator
                        }
                    }

                    // Virtualised Flat-Grouped Timeline + timeline-level HoverToolbar & ReactorFlyout
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        ListView {
                            id: timelineListView
                            anchors.fill: parent
                            clip: true
                            topMargin: ClarityTokens.space_s12
                            bottomMargin: ClarityTokens.space_s16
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
                                required property string mediaMxcUri
                                required property string mediaFriendlyLabel
                                required property string mediaFilename
                                required property string mediaKind
                                required property string mediaPreviewSource
                                required property int mediaWidth
                                required property int mediaHeight
                                required property double mediaSizeBytes
                                required property double mediaDurationMs
                                required property bool isVoiceNote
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

                                    Item {
                                        visible: msgDelegate.showDateSeparator
                                        width: parent.width
                                        height: 32

                                        Rectangle {
                                            anchors.centerIn: parent
                                            radius: height / 2
                                            color: ClarityTokens.surfaceRaised
                                            implicitHeight: 22
                                            implicitWidth: dateTxt.implicitWidth + ClarityTokens.space_s16

                                            Text {
                                                id: dateTxt
                                                anchors.centerIn: parent
                                                text: msgDelegate.dateLabel
                                                color: ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: ClarityTokens.fontWeight_caption
                                            }
                                        }
                                    }

                                    Item {
                                        visible: msgDelegate.showUnreadDivider
                                        width: parent.width
                                        height: 24

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: ClarityTokens.layout_rowGutter
                                            anchors.rightMargin: ClarityTokens.layout_rowGutter
                                            spacing: ClarityTokens.space_s8

                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                                color: ClarityTokens.accent
                                            }

                                            Text {
                                                text: ClarityStrings.timelineNewMessages
                                                color: ClarityTokens.accent
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: ClarityTokens.fontWeight_caption
                                            }
                                        }
                                    }

                                    Rectangle {
                                        width: parent.width
                                        implicitHeight: rowBody.implicitHeight + (msgDelegate.isGroupStart ? ClarityTokens.space_s12 : ClarityTokens.space_s2) + ClarityTokens.space_s4
                                        height: implicitHeight
                                        color: msgDelegate.mentionsMe
                                               ? Qt.rgba(ClarityTokens.accent.r, ClarityTokens.accent.g, ClarityTokens.accent.b, 0.08)
                                               : (msgHover.hovered ? ClarityTokens.surfaceHover : "transparent")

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

                                        Rectangle {
                                            visible: msgDelegate.mentionsMe
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            width: 2
                                            color: ClarityTokens.accent
                                        }

                                        Row {
                                            id: rowBody
                                            x: ClarityTokens.layout_rowGutter
                                            y: msgDelegate.isGroupStart ? ClarityTokens.space_s12 : ClarityTokens.space_s2
                                            width: Math.min(parent.width - ClarityTokens.layout_rowGutter * 2,
                                                            ClarityTokens.layout_textMeasure + ClarityTokens.avatar_message + ClarityTokens.space_s12)
                                            spacing: ClarityTokens.space_s12

                                            Item {
                                                width: ClarityTokens.avatar_message
                                                height: msgDelegate.isGroupStart ? ClarityTokens.avatar_message : ClarityTokens.lineHeight_body

                                                ClarityAvatar {
                                                    visible: msgDelegate.isGroupStart
                                                    anchors.top: parent.top
                                                    mxcUri: msgDelegate.senderAvatarMxc
                                                    monogram: msgDelegate.senderAvatarMonogram
                                                    colorIndex: msgDelegate.senderAvatarColorIndex
                                                    size: ClarityTokens.avatar_message
                                                    ringColor: ClarityTokens.surfaceCanvas
                                                }

                                                Text {
                                                    visible: !msgDelegate.isGroupStart && msgHover.hovered
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: msgDelegate.timeText
                                                    color: ClarityTokens.textTertiary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }
                                            }

                                            Column {
                                                width: Math.min(parent.width - ClarityTokens.avatar_message - ClarityTokens.space_s12,
                                                                ClarityTokens.layout_textMeasure)
                                                spacing: ClarityTokens.space_s4

                                                Row {
                                                    visible: msgDelegate.isGroupStart
                                                    spacing: ClarityTokens.space_s8

                                                    Text {
                                                        text: msgDelegate.senderName
                                                        color: ClarityTokens.textPrimary
                                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                                    }

                                                    Text {
                                                        anchors.baseline: parent.children[0].baseline
                                                        text: msgDelegate.timeText
                                                        color: ClarityTokens.textSecondary
                                                        font.pixelSize: ClarityTokens.fontSize_caption
                                                    }
                                                }

                                                Text {
                                                    visible: text.length > 0
                                                    width: parent.width
                                                    text: {
                                                        // Never duplicate attachment filename as caption (Clarity §3.5 / WP-UI1)
                                                        if (msgDelegate.mediaKind.length > 0 &&
                                                            msgDelegate.mediaFilename.length > 0 &&
                                                            msgDelegate.bodyPlain.trim() === msgDelegate.mediaFilename.trim()) {
                                                            return ""
                                                        }
                                                        if (msgDelegate.bodyPlain.length === 0) return ""
                                                        return msgDelegate.isEdited
                                                               ? (msgDelegate.bodyPlain + " " + ClarityStrings.timelineEdited)
                                                               : msgDelegate.bodyPlain
                                                    }
                                                    color: ClarityTokens.textPrimary
                                                    font.pixelSize: ClarityTokens.fontSize_body
                                                    lineHeight: ClarityTokens.lineHeight_body
                                                    lineHeightMode: Text.FixedHeight
                                                    wrapMode: Text.Wrap
                                                }

                                                MediaCard {
                                                    visible: msgDelegate.mediaKind.length > 0
                                                    mediaId: msgDelegate.messageId
                                                    mediaKind: msgDelegate.mediaKind
                                                    mediaSource: msgDelegate.mediaMxcUri.length > 0
                                                                 ? ("image://alkemio-media/" + encodeURIComponent(msgDelegate.mediaMxcUri))
                                                                 : msgDelegate.mediaPreviewSource
                                                    previewSource: msgDelegate.mediaPreviewSource
                                                    filename: msgDelegate.mediaFilename
                                                    friendlyLabel: msgDelegate.mediaFriendlyLabel
                                                    isVoiceNote: msgDelegate.isVoiceNote
                                                    mediaWidth: msgDelegate.mediaWidth
                                                    mediaHeight: msgDelegate.mediaHeight
                                                    sizeBytes: msgDelegate.mediaSizeBytes
                                                    durationMs: msgDelegate.mediaDurationMs
                                                    onOpenLightboxRequested: {
                                                        root.openLightboxRequested([{
                                                            mediaKind: msgDelegate.mediaKind,
                                                            source: msgDelegate.mediaPreviewSource,
                                                            width: msgDelegate.mediaWidth,
                                                            height: msgDelegate.mediaHeight,
                                                            senderName: msgDelegate.senderName,
                                                            senderMonogram: msgDelegate.senderAvatarMonogram,
                                                            senderColorIndex: msgDelegate.senderAvatarColorIndex,
                                                            dateText: msgDelegate.timeText,
                                                            caption: msgDelegate.bodyPlain
                                                        }], 0)
                                                    }
                                                }

                                                Flow {
                                                    visible: msgDelegate.reactions && msgDelegate.reactions.length > 0
                                                    width: parent.width
                                                    spacing: ClarityTokens.space_s4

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

                    // Unified ComposerBar
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(60, composerRow.implicitHeight + ClarityTokens.space_s24)
                        color: ClarityTokens.surfaceCanvas

                        Rectangle {
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        RowLayout {
                            id: composerRow
                            anchors.fill: parent
                            anchors.margins: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionPlus
                                accessibleLabel: ClarityStrings.composerAttachFile
                            }

                            TextField {
                                id: composerInput
                                Layout.fillWidth: true
                                Layout.minimumHeight: 36
                                placeholderText: root.appController && root.appController.selectedRoomTitle.length > 0
                                                 ? ClarityStrings.format(ClarityStrings.composerPlaceholderChat, { name: root.appController.selectedRoomTitle })
                                                 : ClarityStrings.composerPlaceholderChat
                                color: ClarityTokens.textPrimary
                                placeholderTextColor: ClarityTokens.textTertiary
                                font.pixelSize: ClarityTokens.fontSize_body
                                leftPadding: ClarityTokens.space_s12
                                rightPadding: ClarityTokens.space_s12

                                background: Rectangle {
                                    radius: ClarityTokens.radius_r14
                                    color: ClarityTokens.surfaceRaised
                                    border.width: composerInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: composerInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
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
                                iconSource: ClarityIcons.composerSend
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

            // 4. Optional Collapsible Trailing Inspector
            Rectangle {
                visible: root.inspectorOpen
                SplitView.minimumWidth: ClarityTokens.layout_inspectorMinWidth
                SplitView.preferredWidth: ClarityTokens.layout_inspectorDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_inspectorMaxWidth
                SplitView.fillHeight: true
                color: ClarityTokens.surfaceSidebar

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: ClarityTokens.layout_headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12

                            Text {
                                Layout.fillWidth: true
                                text: root.appController && root.appController.inspectorMode === "search"
                                      ? ClarityStrings.inspectorSearch
                                      : ClarityStrings.inspectorChatInfo
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionClose
                                accessibleLabel: ClarityStrings.inspectorClose
                                onClicked: if (root.appController) root.appController.setInspectorMode("")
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

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: ClarityTokens.space_s16
                        spacing: ClarityTokens.space_s16

                        ClarityAvatar {
                            Layout.alignment: Qt.AlignHCenter
                            monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                            colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                            size: ClarityTokens.avatar_info
                            ringColor: ClarityTokens.surfaceSidebar
                        }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: root.appController ? root.appController.selectedRoomTitle : ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_title
                            font.weight: ClarityTokens.fontWeight_title
                        }

                        Text {
                            visible: root.appController && root.appController.members.count > 0
                            text: ClarityStrings.format(ClarityStrings.headerPeopleCount, {
                                count: root.appController ? root.appController.members.count : 0
                            })
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: ClarityTokens.fontWeight_caption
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
                                    spacing: ClarityTokens.space_s8

                                    ClarityAvatar {
                                        monogram: avatarMonogram
                                        colorIndex: avatarColorIndex
                                        size: ClarityTokens.avatar_compact
                                        online: isOnline
                                        ringColor: ClarityTokens.surfaceSidebar
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: displayName
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: roleLabel.length > 0
                                        text: roleLabel
                                        color: ClarityTokens.textTertiary
                                        font.pixelSize: ClarityTokens.fontSize_caption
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
