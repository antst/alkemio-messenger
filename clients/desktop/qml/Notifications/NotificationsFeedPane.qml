import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Alkemio In-App Notifications Feed (Slice 4 / WP-UI4):
// Rail bell section showing Alkemio platform notifications (Spaces, Challenges, Invites, Mentions)
// with All / Unread filter, Mark all read, Load more pagination, and click-to-open-in-browser.
Rectangle {
    id: root

    property var appController: null
    readonly property var feedModel: appController ? appController.notifications : null

    color: ClarityTokens.surfaceCanvas

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Feed Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.layout_timelineHorizontalPadding
                anchors.rightMargin: ClarityTokens.layout_timelineHorizontalPadding
                spacing: ClarityTokens.space_s12

                Text {
                    text: ClarityStrings.feedTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                }

                // All / Unread filter pills
                Row {
                    spacing: ClarityTokens.space_s4

                    ClarityPill {
                        objectName: "feedFilterAll"
                        text: ClarityStrings.feedTabAll
                        selected: !root.feedModel || root.feedModel.filter === "all"
                        onClicked: if (root.feedModel) root.feedModel.filter = "all"
                    }

                    ClarityPill {
                        objectName: "feedFilterUnread"
                        text: ClarityStrings.feedTabUnread
                        badgeCount: root.feedModel ? root.feedModel.unreadCount : 0
                        selected: root.feedModel && root.feedModel.filter === "unread"
                        onClicked: if (root.feedModel) root.feedModel.filter = "unread"
                    }
                }

                Item { Layout.fillWidth: true }

                ClarityButton {
                    objectName: "feedMarkAllReadBtn"
                    variant: "ghost"
                    implicitHeight: 30
                    enabled: root.feedModel && root.feedModel.unreadCount > 0
                    iconSource: ClarityIcons.actionCheckDouble
                    text: ClarityStrings.feedMarkAllRead
                    onClicked: if (root.appController) root.appController.markAllNotificationsRead()
                }

                ClarityButton {
                    variant: "icon"
                    iconSource: ClarityIcons.statusRefresh
                    accessibleLabel: ClarityStrings.timelineRetry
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

        // Scrollable Feed List
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: feedListView
                objectName: "notificationsFeedList"
                anchors.fill: parent
                clip: true
                topMargin: ClarityTokens.space_s12
                bottomMargin: ClarityTokens.space_s24
                spacing: ClarityTokens.space_s8
                model: root.feedModel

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

                    width: ListView.view.width
                    implicitHeight: notifCard.implicitHeight
                    height: implicitHeight

                    Rectangle {
                        id: notifCard
                        x: ClarityTokens.layout_timelineHorizontalPadding
                        width: Math.max(0, parent.width - ClarityTokens.layout_timelineHorizontalPadding * 2)
                        implicitHeight: cardRow.implicitHeight + ClarityTokens.space_s24
                        height: implicitHeight
                        radius: ClarityTokens.radius_r14
                        color: notifHover.hovered
                               ? ClarityTokens.surfaceHover
                               : (!notifDelegate.isRead
                                  ? Qt.rgba(ClarityTokens.accent.r, ClarityTokens.accent.g, ClarityTokens.accent.b, 0.06)
                                  : ClarityTokens.surfaceRaised)
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: !notifDelegate.isRead
                                      ? Qt.rgba(ClarityTokens.accent.r, ClarityTokens.accent.g, ClarityTokens.accent.b, 0.25)
                                      : ClarityTokens.separator

                        HoverHandler { id: notifHover }

                        Rectangle {
                            visible: !notifDelegate.isRead
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s16
                            width: 8
                            height: 8
                            radius: 4
                            color: ClarityTokens.accent
                            z: 2
                        }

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
                                    const forceBrowser = (mouse.modifiers & Qt.ControlModifier) !== 0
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
                        }

                        Menu {
                            id: notifContextMenu
                            MenuItem {
                                visible: notifDelegate.hasDocumentTarget && notifDelegate.documentKind === "memo"
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.feedOpenMemo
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
                                visible: notifDelegate.browserUrl.length > 0 || notifDelegate.documentUrl.length > 0
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.docOpenInBrowser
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
                        }

                        RowLayout {
                            id: cardRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s16
                            spacing: ClarityTokens.space_s12

                            ClarityAvatar {
                                Layout.alignment: Qt.AlignTop
                                mxcUri: notifDelegate.actorAvatarMxc
                                monogram: notifDelegate.actorAvatarMonogram.length > 0 ? notifDelegate.actorAvatarMonogram : "AL"
                                colorIndex: notifDelegate.actorAvatarColorIndex
                                size: ClarityTokens.avatar_message
                                ringColor: ClarityTokens.surfaceCanvas
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Rectangle {
                                        visible: notifDelegate.category.length > 0
                                        radius: ClarityTokens.radius_r4
                                        color: ClarityTokens.surfaceSelected
                                        implicitHeight: 18
                                        implicitWidth: catTxt.implicitWidth + ClarityTokens.space_s8

                                        Text {
                                            id: catTxt
                                            anchors.centerIn: parent
                                            text: notifDelegate.category
                                            color: ClarityTokens.accent
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: Font.Medium
                                        }
                                    }

                                    Text {
                                        text: notifDelegate.timestampText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }

                                    Item { Layout.fillWidth: true }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: notifDelegate.title
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                                    font.weight: notifDelegate.isRead ? Font.Normal : ClarityTokens.fontWeight_rowTitle
                                    wrapMode: Text.Wrap
                                }

                                Text {
                                    visible: notifDelegate.body.length > 0
                                    Layout.fillWidth: true
                                    text: notifDelegate.body
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    wrapMode: Text.Wrap
                                }
                            }

                            Rectangle {
                                visible: notifDelegate.hasDocumentTarget || notifDelegate.browserUrl.length > 0
                                radius: ClarityTokens.radius_capsule
                                color: notifDelegate.hasDocumentTarget
                                       ? (notifHover.hovered ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceRaised)
                                       : "transparent"
                                border.width: notifDelegate.hasDocumentTarget ? Clarity.hairline(Screen.devicePixelRatio) : 0
                                border.color: ClarityTokens.separator
                                implicitHeight: notifDelegate.hasDocumentTarget ? 26 : actionRow.implicitHeight
                                implicitWidth: actionRow.implicitWidth + (notifDelegate.hasDocumentTarget ? ClarityTokens.space_s16 : 0)

                                Row {
                                    id: actionRow
                                    anchors.centerIn: parent
                                    spacing: ClarityTokens.space_s4

                                    ClarityIcon {
                                        visible: notifDelegate.hasDocumentTarget
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconUrl: notifDelegate.documentKind === "whiteboard"
                                                 ? ClarityIcons.docWhiteboard
                                                 : ClarityIcons.docMemo
                                        size: 14
                                        color: ClarityTokens.accent
                                    }

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: notifDelegate.hasDocumentTarget
                                              ? (notifDelegate.documentKind === "whiteboard"
                                                 ? ClarityStrings.feedOpenWhiteboard
                                                 : ClarityStrings.feedOpenMemo)
                                              : ClarityStrings.feedOpenInBrowser
                                        color: ClarityTokens.accent
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: Font.Medium
                                    }

                                    ClarityIcon {
                                        visible: !notifDelegate.hasDocumentTarget
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconUrl: ClarityIcons.messageExternalLink
                                        size: 14
                                        color: notifHover.hovered ? ClarityTokens.accent : ClarityTokens.textTertiary
                                    }
                                }
                            }
                        }
                    }
                }

                footer: Item {
                    visible: root.feedModel && root.feedModel.hasNextPage
                    width: ListView.view ? ListView.view.width : 0
                    height: visible ? 52 : 0

                    ClarityButton {
                        anchors.centerIn: parent
                        variant: "secondary"
                        text: ClarityStrings.feedLoadMore
                        onClicked: if (root.appController) root.appController.refreshNotificationsFeed(true)
                    }
                }
            }

            // Calm empty state
            ColumnLayout {
                visible: root.feedModel && root.feedModel.count === 0 && !root.feedModel.loading && !root.feedModel.loadFailed
                anchors.centerIn: parent
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    Layout.alignment: Qt.AlignHCenter
                    iconUrl: ClarityIcons.navActivity
                    size: 28
                    color: ClarityTokens.textTertiary
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: ClarityStrings.feedEmptyTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: ClarityStrings.feedEmptyBody
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                }
            }
        }
    }
}
