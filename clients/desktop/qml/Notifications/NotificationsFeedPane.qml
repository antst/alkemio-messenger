import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// ADR-0016 Activity List Sidebar (Column 2, 280-360 px):
// Compact selectable notifications list with All / Unread / Mentions / Invitations filter chips,
// Mark all read, trailing target-type glyph, single-click select into Column 3, and double-click open.
Rectangle {
    id: root
    objectName: "notificationsFeedPane"

    property var appController: null
    readonly property var feedModel: appController ? appController.notifications : null
    readonly property string selectedNotificationId: appController ? appController.selectedNotificationId : ""

    function scrollChipsByWheelDelta(deltaX, deltaY) {
        const maxX = Math.max(0, filterChipsFlick.contentWidth - filterChipsFlick.width)
        if (maxX <= 0) return
        const rawDelta = Math.abs(deltaY) > Math.abs(deltaX) ? deltaY : deltaX
        const step = -(rawDelta / 120.0) * 64.0
        filterChipsFlick.contentX = Math.max(0, Math.min(maxX, filterChipsFlick.contentX + step))
    }

    function targetGlyphIcon(notificationId, hasDoc, docKind, browserUrl) {
        if (appController && typeof appController.notificationTargetType === "function") {
            const t = appController.notificationTargetType(notificationId)
            if (t === "memo") return ClarityIcons.docMemo
            if (t === "whiteboard") return ClarityIcons.docWhiteboard
            if (t === "chat") return ClarityIcons.navChats
            if (t === "browser") return ClarityIcons.messageExternalLink
            return ""
        }
        if (hasDoc) return docKind === "whiteboard" ? ClarityIcons.docWhiteboard : ClarityIcons.docMemo
        return browserUrl && browserUrl.length > 0 ? ClarityIcons.messageExternalLink : ""
    }

    onSelectedNotificationIdChanged: {
        if (!selectedNotificationId || !feedModel) return
        for (let i = 0; i < feedListView.count; ++i) {
            const item = feedListView.itemAtIndex(i)
            if (item && item.notificationId === selectedNotificationId) {
                feedListView.positionViewAtIndex(i, ListView.Contain)
                return
            }
        }
    }

    color: ClarityTokens.surfaceSidebar

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Sidebar Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                Text {
                    Layout.fillWidth: true
                    text: ClarityStrings.feedTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                    elide: Text.ElideRight
                }

                ClarityButton {
                    objectName: "feedMarkAllReadBtn"
                    variant: "icon"
                    enabled: root.feedModel && root.feedModel.unreadCount > 0
                    iconSource: ClarityIcons.actionCheckDouble
                    accessibleLabel: ClarityStrings.feedMarkAllRead
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.feedMarkAllRead
                    onClicked: if (root.appController) root.appController.markAllNotificationsRead()
                }

                ClarityButton {
                    objectName: "feedRefreshBtn"
                    variant: "icon"
                    iconSource: ClarityIcons.statusRefresh
                    accessibleLabel: ClarityStrings.timelineRetry
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.timelineRetry
                    onClicked: if (root.appController) root.appController.refreshNotificationsFeed(false)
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

        // Filter Chips Strip: All | Unread | Mentions | Invitations
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 42

            Flickable {
                id: filterChipsFlick
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                clip: true
                contentWidth: filterChipsRow.implicitWidth
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds

                WheelHandler {
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: (wheel) => {
                        root.scrollChipsByWheelDelta(wheel.angleDelta.x, wheel.angleDelta.y)
                        wheel.accepted = true
                    }
                }

                Row {
                    id: filterChipsRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: ClarityTokens.space_s4

                    ClarityPill {
                        objectName: "feedFilterAll"
                        text: ClarityStrings.feedTabAll
                        selected: !root.feedModel || root.feedModel.filter === "all"
                        Accessible.checkable: true
                        Accessible.checked: selected
                        onClicked: if (root.feedModel) root.feedModel.filter = "all"
                    }

                    ClarityPill {
                        objectName: "feedFilterUnread"
                        text: ClarityStrings.feedTabUnread
                        badgeCount: root.feedModel ? root.feedModel.unreadCount : 0
                        selected: root.feedModel && root.feedModel.filter === "unread"
                        Accessible.checkable: true
                        Accessible.checked: selected
                        onClicked: if (root.feedModel) root.feedModel.filter = "unread"
                    }

                    ClarityPill {
                        objectName: "feedFilterMentions"
                        text: ClarityStrings.feedTabMentions
                        selected: root.feedModel && root.feedModel.filter === "mentions"
                        Accessible.checkable: true
                        Accessible.checked: selected
                        onClicked: if (root.feedModel) root.feedModel.filter = "mentions"
                    }

                    ClarityPill {
                        objectName: "feedFilterInvitations"
                        text: ClarityStrings.feedTabInvitations
                        selected: root.feedModel && root.feedModel.filter === "invitations"
                        Accessible.checkable: true
                        Accessible.checked: selected
                        onClicked: if (root.feedModel) root.feedModel.filter = "invitations"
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

        // Scrollable Compact Activity List
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: feedListView
                objectName: "notificationsFeedList"
                anchors.fill: parent
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s2
                model: root.feedModel
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Item {
                    id: notifDelegate
                    required property string notificationId
                    required property string category
                    required property string title
                    required property string body
                    required property string actorName
                    required property string actorAvatarMxc
                    required property string actorAvatarMonogram
                    required property int actorAvatarColorIndex
                    required property bool isRead
                    required property string timestampText
                    required property string browserUrl
                    required property bool hasDocumentTarget
                    required property string documentId
                    required property string documentKind
                    required property string documentTitle
                    required property string documentUrl

                    readonly property bool isSelected: root.selectedNotificationId === notificationId
                    readonly property string trailingIcon: root.targetGlyphIcon(
                        notificationId, hasDocumentTarget, documentKind, browserUrl)
                    readonly property string effectiveUrl: documentUrl && documentUrl.length > 0 ? documentUrl : browserUrl
                    readonly property bool hasValidHttpUrl: Boolean(effectiveUrl && /^https?:\/\/[^\/\s]+/i.test(effectiveUrl))

                    width: ListView.view.width
                    implicitHeight: rowCard.implicitHeight
                    height: implicitHeight

                    Rectangle {
                        id: rowCard
                        Accessible.role: Accessible.ListItem
                        Accessible.name: (notifDelegate.isRead ? "" : ClarityStrings.feedStatusUnread + ", ") + notifDelegate.title
                        Accessible.selected: notifDelegate.isSelected
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: rowLayout.implicitHeight + ClarityTokens.space_s20
                        height: implicitHeight
                        radius: ClarityTokens.radius_r10
                        color: notifDelegate.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (rowHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        Behavior on color {
                            enabled: Clarity.fastMs > 0
                            ColorAnimation { duration: Clarity.fastMs }
                        }

                        HoverHandler { id: rowHover }

                        MouseArea {
                            anchors.fill: parent
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: (mouse) => {
                                if (mouse.button === Qt.RightButton) {
                                    notifContextMenu.popup()
                                    return
                                }
                                if (root.appController) {
                                    root.appController.selectNotification(notifDelegate.notificationId)
                                }
                            }
                            onDoubleClicked: (mouse) => {
                                if (mouse.button !== Qt.LeftButton || !root.appController) return
                                const forceBrowser = (mouse.modifiers & Qt.ControlModifier) !== 0
                                root.appController.selectNotification(notifDelegate.notificationId)
                                root.appController.openNotificationItem(
                                    notifDelegate.notificationId,
                                    notifDelegate.browserUrl,
                                    notifDelegate.hasDocumentTarget,
                                    notifDelegate.documentId,
                                    notifDelegate.documentKind,
                                    notifDelegate.documentTitle,
                                    notifDelegate.documentUrl,
                                    forceBrowser)
                            }
                        }

                        Menu {
                            id: notifContextMenu

                            MenuItem {
                                visible: notifDelegate.hasDocumentTarget &&
                                         (notifDelegate.documentKind === "memo" || notifDelegate.documentKind === "whiteboard")
                                height: visible ? implicitHeight : 0
                                text: notifDelegate.documentKind === "whiteboard"
                                      ? ClarityStrings.feedOpenWhiteboard
                                      : ClarityStrings.feedOpenMemo
                                onTriggered: if (root.appController) {
                                    root.appController.openNotificationItem(
                                        notifDelegate.notificationId,
                                        notifDelegate.browserUrl,
                                        true,
                                        notifDelegate.documentId,
                                        notifDelegate.documentKind,
                                        notifDelegate.documentTitle,
                                        notifDelegate.documentUrl,
                                        false)
                                }
                            }

                            MenuItem {
                                visible: notifDelegate.hasValidHttpUrl
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.feedOpenInBrowserAction
                                onTriggered: if (root.appController) {
                                    root.appController.openNotificationItem(
                                        notifDelegate.notificationId,
                                        notifDelegate.browserUrl,
                                        notifDelegate.hasDocumentTarget,
                                        notifDelegate.documentId,
                                        notifDelegate.documentKind,
                                        notifDelegate.documentTitle,
                                        notifDelegate.documentUrl,
                                        true)
                                }
                            }

                            MenuItem {
                                text: notifDelegate.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead
                                onTriggered: if (root.appController) {
                                    root.appController.toggleNotificationRead(notifDelegate.notificationId)
                                }
                            }

                            MenuItem {
                                visible: notifDelegate.hasValidHttpUrl
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.feedCopyLink
                                onTriggered: if (root.appController) {
                                    root.appController.copyNotificationLink(notifDelegate.effectiveUrl)
                                }
                            }
                        }

                        RowLayout {
                            id: rowLayout
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: ClarityTokens.space_s12
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            // Unread dot + Avatar
                            Item {
                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: 2
                                Layout.preferredWidth: ClarityTokens.avatar_message
                                Layout.preferredHeight: ClarityTokens.avatar_message

                                ClarityAvatar {
                                    anchors.centerIn: parent
                                    mxcUri: notifDelegate.actorAvatarMxc
                                    monogram: notifDelegate.actorAvatarMonogram.length > 0 ? notifDelegate.actorAvatarMonogram : "AL"
                                    colorIndex: notifDelegate.actorAvatarColorIndex
                                    size: ClarityTokens.avatar_message
                                    ringColor: notifDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                                }

                                Rectangle {
                                    visible: !notifDelegate.isRead
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.topMargin: -1
                                    anchors.leftMargin: -1
                                    width: 9
                                    height: 9
                                    radius: 4.5
                                    color: ClarityTokens.accent
                                    border.width: 1.5
                                    border.color: notifDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s2

                                // Category + Timestamp + Trailing target-type glyph
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        Layout.fillWidth: true
                                        text: notifDelegate.category.length > 0
                                              ? notifDelegate.category
                                              : notifDelegate.actorName
                                        color: !notifDelegate.isRead ? ClarityTokens.accent : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: !notifDelegate.isRead ? Font.DemiBold : Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: notifDelegate.timestampText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }

                                    ClarityIcon {
                                        visible: notifDelegate.trailingIcon.length > 0
                                        iconUrl: notifDelegate.trailingIcon
                                        size: 13
                                        color: notifDelegate.isSelected
                                               ? ClarityTokens.accent
                                               : ClarityTokens.textTertiary
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: notifDelegate.title
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    font.weight: notifDelegate.isRead ? Font.Normal : Font.DemiBold
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                    lineHeight: 1.25
                                }

                                Text {
                                    visible: notifDelegate.body.length > 0
                                    Layout.fillWidth: true
                                    text: notifDelegate.body
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                    lineHeight: 1.3
                                }
                            }
                        }
                    }
                }

                footer: Item {
                    visible: root.feedModel && root.feedModel.hasNextPage
                    width: ListView.view ? ListView.view.width : 0
                    height: visible ? 50 : 0

                    ClarityButton {
                        anchors.centerIn: parent
                        variant: "secondary"
                        implicitHeight: 32
                        text: ClarityStrings.feedLoadMore
                        onClicked: if (root.appController) root.appController.refreshNotificationsFeed(true)
                    }
                }
            }

            // Sidebar empty state
            ColumnLayout {
                visible: root.feedModel && root.feedModel.count === 0 && !root.feedModel.loading && !root.feedModel.loadFailed
                anchors.centerIn: parent
                width: Math.max(180, parent.width - ClarityTokens.space_s32)
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    Layout.alignment: Qt.AlignHCenter
                    iconUrl: ClarityIcons.navActivity
                    size: 24
                    color: ClarityTokens.textTertiary
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: ClarityStrings.feedEmptyTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    wrapMode: Text.Wrap
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: ClarityStrings.feedEmptyBody
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    wrapMode: Text.Wrap
                }
            }

            // Error state
            ColumnLayout {
                visible: root.feedModel && root.feedModel.loadFailed && root.feedModel.count === 0
                anchors.centerIn: parent
                width: Math.max(180, parent.width - ClarityTokens.space_s32)
                spacing: ClarityTokens.space_s8

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: ClarityStrings.feedErrorLoading
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    font.weight: Font.Medium
                    wrapMode: Text.Wrap
                }

                ClarityButton {
                    Layout.alignment: Qt.AlignHCenter
                    variant: "secondary"
                    implicitHeight: 32
                    text: ClarityStrings.timelineRetry
                    onClicked: if (root.appController) root.appController.refreshNotificationsFeed(false)
                }
            }
        }
    }
}
