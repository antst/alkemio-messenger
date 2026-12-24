import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// ADR-0016 Activity Detail Canvas (Column 3 when Activity is active):
// Centered 680 px reading surface showing either a calm empty state (no selection)
// or a typed Clarity detail card with Memo pop-out / Whiteboard / Chat / Browser CTAs,
// read/unread toggle, and Copy link. Never embeds a Memo editor inline.
Rectangle {
    id: root
    objectName: "activityDetailPane"

    property var appController: null

    readonly property var feedModel: appController ? appController.notifications : null
    readonly property string selectedId: appController ? appController.selectedNotificationId : ""
    readonly property var item: (appController && appController.selectedNotification) ? appController.selectedNotification : ({})
    readonly property bool hasSelection: selectedId.length > 0 && item && item.notificationId === selectedId
    readonly property int unreadCount: feedModel ? feedModel.unreadCount : 0
    readonly property string targetType: hasSelection && item.targetType ? item.targetType : "none"
    readonly property string effectiveUrl: hasSelection && item.effectiveUrl ? item.effectiveUrl : ""
    readonly property bool hasValidHttpUrl: Boolean(effectiveUrl && /^https?:\/\/[^\/\s]+/i.test(effectiveUrl))
    readonly property bool isRead: hasSelection ? Boolean(item.isRead) : false
    readonly property bool isOfficeTarget: targetType === "office_text" || targetType === "office_sheet" ||
                                           targetType === "office_slides" || targetType === "office_drawing"
    readonly property string targetRoomId: (hasSelection && item.targetRoomId) ? String(item.targetRoomId) : ""
    readonly property string targetMessageId: (hasSelection && item.targetMessageId) ? String(item.targetMessageId) : ""
    readonly property string targetSpaceId: (hasSelection && item.targetSpaceId) ? String(item.targetSpaceId) : ""
    readonly property string targetPostId: (hasSelection && item.targetPostId) ? String(item.targetPostId) : ""
    readonly property string targetRequestId: (hasSelection && item.targetRequestId) ? String(item.targetRequestId) : ""
    readonly property bool isSpaceInvitation: {
        if (!hasSelection) return false
        if (item.isActionableSpaceInvitation !== undefined) {
            return Boolean(item.isActionableSpaceInvitation)
        }
        if (targetRequestId.length === 0 || targetSpaceId.length === 0) return false
        const kindLower = item.kind ? String(item.kind).toLowerCase() : ""
        return kindLower === "invitation_received" || kindLower === "vc_invited"
    }
    readonly property bool hasSpaceTarget:
        Boolean(hasSelection && targetSpaceId.length > 0 && !item.hasDocumentTarget && !isSpaceInvitation)
    readonly property var requestEvents: (hasSelection && item.requestAvailableEvents) ? item.requestAvailableEvents : []
    readonly property string acceptEventVerb: {
        for (let i = 0; i < requestEvents.length; ++i) {
            const ev = String(requestEvents[i])
            if (ev.toLowerCase().indexOf("accept") >= 0) return ev
        }
        return "ACCEPT"
    }
    readonly property string declineEventVerb: {
        for (let i = 0; i < requestEvents.length; ++i) {
            const ev = String(requestEvents[i])
            if (ev.toLowerCase().indexOf("reject") >= 0 || ev.toLowerCase().indexOf("cancel") >= 0) return ev
        }
        return "REJECT"
    }
    readonly property bool hasCommentDeepLink: targetRoomId.length > 0 && targetMessageId.length > 0
    readonly property int queueIndex: (appController && appController.activityQueueIndex !== undefined) ? appController.activityQueueIndex : -1
    readonly property int queueTotal: (appController && appController.activityQueueTotal !== undefined) ? appController.activityQueueTotal : 0

    readonly property string kindBadgeLabel: {
        if (!hasSelection) return ""
        if (targetType === "memo") return ClarityStrings.feedKindMemo
        if (targetType === "whiteboard") return ClarityStrings.feedKindWhiteboard
        if (targetType === "office_sheet") return ClarityStrings.officeTypeSheet
        if (targetType === "office_slides") return ClarityStrings.officeTypeSlides
        if (targetType === "office_drawing") return ClarityStrings.officeTypeDrawing
        if (targetType === "office_text") return ClarityStrings.officeTypeText
        if (item.isInvitation) return ClarityStrings.feedKindInvitation
        if (item.isMention) return ClarityStrings.feedKindMention
        if (item.isSpaceUpdate) return ClarityStrings.feedKindSpace
        return item.category && item.category.length > 0 ? item.category : ClarityStrings.feedKindUpdate
    }

    readonly property string kindBadgeIcon: {
        if (targetType === "memo") return ClarityIcons.docMemo
        if (targetType === "whiteboard") return ClarityIcons.docWhiteboard
        if (targetType === "office_sheet") return ClarityIcons.docOfficeSheet
        if (targetType === "office_slides") return ClarityIcons.docOfficeSlides
        if (targetType === "office_drawing") return ClarityIcons.docOfficeDrawing
        if (targetType === "office_text") return ClarityIcons.docOfficeText
        if (targetType === "chat") return ClarityIcons.navChats
        if (item.isInvitation) return ClarityIcons.peopleUserPlus
        if (item.isSpaceUpdate) return ClarityIcons.navSpaces
        return ClarityIcons.navActivity
    }

    readonly property string primaryActionLabel: {
        if (targetType === "memo") return ClarityStrings.feedOpenMemo
        if (targetType === "whiteboard") return ClarityStrings.feedOpenWhiteboard
        if (isOfficeTarget) return ClarityStrings.officeOpenDocument
        if (targetType === "chat") return ClarityStrings.feedOpenChat
        return ClarityStrings.feedOpenInBrowserAction
    }

    readonly property string primaryActionIcon: {
        if (targetType === "memo") return ClarityIcons.docMemo
        if (targetType === "whiteboard") return ClarityIcons.docWhiteboard
        if (isOfficeTarget) return kindBadgeIcon
        if (targetType === "chat") return ClarityIcons.navChats
        return ClarityIcons.messageExternalLink
    }

    readonly property string contextHintText: {
        if (!hasSelection || hasSpaceTarget) return ""
        if (item.isSpaceUpdate) return ClarityStrings.feedSpaceBrowserHint
        return ""
    }

    readonly property string urlHost: {
        if (!effectiveUrl || effectiveUrl.length === 0) return ""
        const match = effectiveUrl.match(/^https?:\/\/([^\/?#]+)/i)
        return match ? match[1] : ""
    }

    readonly property string unreadSummaryText: {
        if (unreadCount <= 0) return ""
        if (unreadCount === 1) return ClarityStrings.feedUnreadCountOne
        return ClarityStrings.feedUnreadCountMany.replace("{count}", String(unreadCount))
    }

    color: ClarityTokens.surfaceCanvas

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Header bar aligned cleanly with Column 2's header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s24
                anchors.rightMargin: ClarityTokens.space_s20
                spacing: ClarityTokens.space_s12

                Rectangle {
                    visible: root.hasSelection
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceSelected
                    implicitHeight: 24
                    implicitWidth: headerKindRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: headerKindRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s4

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: root.kindBadgeIcon
                            size: 13
                            color: ClarityTokens.accent
                        }

                        Text {
                            objectName: "activityDetailKindBadge"
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.kindBadgeLabel
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                // Queue Reader stepper (`1 / N` + Next + Done) for Needs You items
                RowLayout {
                    visible: root.queueTotal > 0
                    objectName: "activityQueueReaderBar"
                    spacing: ClarityTokens.space_s8

                    Text {
                        objectName: "activityQueueCounterText"
                        textFormat: Text.PlainText
                        text: root.queueIndex >= 0
                              ? ((root.queueIndex + 1) + " / " + root.queueTotal)
                              : (ClarityStrings.activityNeedsYou + " (" + root.queueTotal + ")")
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }

                    ClarityButton {
                        objectName: "activityQueueNextBtn"
                        variant: "secondary"
                        implicitHeight: 28
                        enabled: root.queueIndex < 0 || (root.queueIndex + 1 < root.queueTotal)
                        text: ClarityStrings.activityQueueNext
                        onClicked: if (root.appController && typeof root.appController.activityQueueNext === "function") {
                            root.appController.activityQueueNext()
                        }
                    }

                    ClarityButton {
                        objectName: "activityQueueDoneBtn"
                        visible: root.hasSelection && root.queueIndex >= 0
                        variant: "primary"
                        implicitHeight: 28
                        text: ClarityStrings.activityQueueDone
                        onClicked: if (root.appController && typeof root.appController.activityQueueDone === "function") {
                            root.appController.activityQueueDone()
                        }
                    }
                }

                ClarityButton {
                    objectName: "activityHeaderClearSelectionBtn"
                    visible: root.hasSelection
                    variant: "icon"
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.feedActivityClear
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.feedActivityClear
                    onClicked: if (root.appController) root.appController.clearNotificationSelection()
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

        // Body Canvas: Empty state or centered 680 px reading card
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            // State A: Calm empty state (no notification selected)
            ColumnLayout {
                id: emptyStateBox
                objectName: "activityDetailEmptyState"
                visible: !root.hasSelection
                anchors.centerIn: parent
                width: Math.min(420, parent.width - ClarityTokens.space_s32 * 2)
                spacing: ClarityTokens.space_s12

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 52
                    Layout.preferredHeight: 52
                    radius: ClarityTokens.radius_r14
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: ClarityIcons.navActivity
                        size: 24
                        color: ClarityTokens.textTertiary
                    }
                }

                Text {
                    objectName: "activityEmptyTitle"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: (root.feedModel && root.feedModel.count === 0)
                          ? ClarityStrings.feedEmptyTitle
                          : ClarityStrings.feedSelectTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                    wrapMode: Text.Wrap
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: (root.feedModel && root.feedModel.count === 0)
                          ? ClarityStrings.feedEmptyBody
                          : ClarityStrings.feedSelectBody
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    wrapMode: Text.Wrap
                    lineHeight: 1.4
                }

                Rectangle {
                    visible: root.unreadCount > 0
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: ClarityTokens.space_s4
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceSelected
                    implicitHeight: 26
                    implicitWidth: unreadSummaryTxt.implicitWidth + ClarityTokens.space_s16

                    Text {
                        id: unreadSummaryTxt
                        objectName: "activityEmptyUnreadCount"
                        anchors.centerIn: parent
                        text: root.unreadSummaryText
                        color: ClarityTokens.accent
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                    }
                }

                ClarityButton {
                    objectName: "activityEmptyMarkAllReadBtn"
                    visible: root.unreadCount > 0
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: ClarityTokens.space_s4
                    variant: "secondary"
                    implicitHeight: 34
                    iconSource: ClarityIcons.actionCheckDouble
                    text: ClarityStrings.feedMarkAllRead
                    onClicked: if (root.appController) root.appController.markAllNotificationsRead()
                }
            }

            // State B: Selected notification detail card (centered 680 px max measure)
            Flickable {
                id: detailScroll
                visible: root.hasSelection
                anchors.fill: parent
                clip: true
                contentWidth: width
                contentHeight: detailCenterColumn.implicitHeight + ClarityTokens.space_s32 * 2
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                Item {
                    id: detailCenterColumn
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: ClarityTokens.space_s32
                    width: Math.min(680, Math.max(280, detailScroll.width - ClarityTokens.space_s32 * 2))
                    implicitHeight: detailCard.implicitHeight
                    height: implicitHeight

                    Rectangle {
                        id: detailCard
                        objectName: "activityDetailCard"
                        Accessible.role: Accessible.Pane
                        Accessible.name: root.item.title ? root.item.title : ClarityStrings.feedTitle
                        anchors.left: parent.left
                        anchors.right: parent.right
                        implicitHeight: cardInner.implicitHeight + ClarityTokens.space_s24 * 2
                        height: implicitHeight
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.separator

                        ColumnLayout {
                            id: cardInner
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s24
                            spacing: ClarityTokens.space_s16

                            // Card Header: Actor avatar, name, timestamp, and Read/Unread badge
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s12

                                ClarityAvatar {
                                    Layout.alignment: Qt.AlignVCenter
                                    mxcUri: root.item.actorAvatarMxc ? root.item.actorAvatarMxc : ""
                                    monogram: (root.item.actorAvatarMonogram && root.item.actorAvatarMonogram.length > 0)
                                              ? root.item.actorAvatarMonogram : "AL"
                                    colorIndex: root.item.actorAvatarColorIndex !== undefined
                                                ? root.item.actorAvatarColorIndex : 0
                                    size: ClarityTokens.avatar_list
                                    ringColor: ClarityTokens.surfaceRaised
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s2

                                    Text {
                                        objectName: "activityDetailActorName"
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (root.item.actorName && root.item.actorName.length > 0)
                                              ? root.item.actorName
                                              : root.kindBadgeLabel
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: root.item.fullTimestampText && root.item.fullTimestampText.length > 0
                                              ? root.item.fullTimestampText
                                              : (root.item.timestampText ? root.item.timestampText : "")
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }

                                // Read / Unread status pill
                                Rectangle {
                                    objectName: "activityDetailReadStatusPill"
                                    Layout.alignment: Qt.AlignTop
                                    radius: ClarityTokens.radius_capsule
                                    color: root.isRead ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceSelected
                                    border.width: root.isRead ? Clarity.hairline(Screen.devicePixelRatio) : 0
                                    border.color: ClarityTokens.separator
                                    implicitHeight: 24
                                    implicitWidth: statusPillRow.implicitWidth + ClarityTokens.space_s12

                                    Row {
                                        id: statusPillRow
                                        anchors.centerIn: parent
                                        spacing: 5

                                        Rectangle {
                                            visible: !root.isRead
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 6
                                            height: 6
                                            radius: 3
                                            color: ClarityTokens.accent
                                        }

                                        Text {
                                            objectName: "activityDetailReadStatusText"
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: root.isRead ? ClarityStrings.feedStatusRead : ClarityStrings.feedStatusUnread
                                            color: root.isRead ? ClarityTokens.textSecondary : ClarityTokens.accent
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: Font.Medium
                                        }
                                    }
                                }
                            }

                            // Hairline separator
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                color: ClarityTokens.separator
                            }

                            // Notification Title
                            Text {
                                objectName: "activityDetailTitle"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: root.item.title ? root.item.title : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                                wrapMode: Text.Wrap
                                lineHeight: 1.3
                            }

                            // Notification Body
                            Text {
                                objectName: "activityDetailBody"
                                visible: Boolean(root.item.body && root.item.body.length > 0)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: root.item.body ? root.item.body : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_body
                                wrapMode: Text.Wrap
                                lineHeight: 1.48
                            }

                            // Context Hint (Whiteboard / Space web notice)
                            Rectangle {
                                objectName: "activityDetailContextHint"
                                visible: root.contextHintText.length > 0
                                Layout.fillWidth: true
                                implicitHeight: hintRow.implicitHeight + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_r6
                                color: ClarityTokens.surfaceCanvas
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.separator

                                RowLayout {
                                    id: hintRow
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: ClarityTokens.space_s12
                                    anchors.rightMargin: ClarityTokens.space_s12
                                    spacing: ClarityTokens.space_s8

                                    ClarityIcon {
                                        Layout.alignment: Qt.AlignVCenter
                                        iconUrl: root.targetType === "whiteboard"
                                                 ? ClarityIcons.docWhiteboard
                                                 : ClarityIcons.navSpaces
                                        size: 15
                                        color: ClarityTokens.textTertiary
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.contextHintText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }

                            // Typed Action Bar (Primary CTA + Open in Browser + Copy link)
                            Flow {
                                Layout.fillWidth: true
                                Layout.topMargin: ClarityTokens.space_s4
                                spacing: ClarityTokens.space_s8

                                // Inline Accept / Decline for Space Invitations (exact ACCEPT / REJECT verb)
                                ClarityButton {
                                    objectName: "activityDetailAcceptInviteBtn"
                                    visible: root.isSpaceInvitation
                                    variant: "primary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.actionCheck
                                    text: ClarityStrings.activityAcceptInvite
                                    onClicked: if (root.appController && typeof root.appController.respondToSpaceInvitation === "function") {
                                        root.appController.respondToSpaceInvitation(
                                            root.targetRequestId, root.acceptEventVerb, root.selectedId)
                                    }
                                }

                                ClarityButton {
                                    objectName: "activityDetailDeclineInviteBtn"
                                    visible: root.isSpaceInvitation
                                    variant: "secondary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.actionClose
                                    text: ClarityStrings.activityDeclineInvite
                                    onClicked: if (root.appController && typeof root.appController.respondToSpaceInvitation === "function") {
                                        root.appController.respondToSpaceInvitation(
                                            root.targetRequestId, root.declineEventVerb, root.selectedId)
                                    }
                                }

                                // In-app Open in Space CTA (replaces stale web-only Space hint!)
                                ClarityButton {
                                    objectName: "activityDetailOpenSpaceBtn"
                                    visible: root.hasSpaceTarget
                                    variant: "primary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.navSpaces
                                    text: qsTr("Open in Space")
                                    onClicked: if (root.appController && typeof root.appController.openSpaceFromNotification === "function") {
                                        root.appController.openSpaceFromNotification(
                                            root.targetSpaceId, root.targetPostId, root.selectedId)
                                    }
                                }

                                // Exact Comment Deep-Link (`/rooms/{roomId}/context/{eventId}`)
                                ClarityButton {
                                    objectName: "activityDetailCommentDeepLinkBtn"
                                    visible: root.hasCommentDeepLink
                                    variant: "secondary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.spacesDiscussion
                                    text: ClarityStrings.spacesComments
                                    onClicked: if (root.appController && typeof root.appController.openCommentDeepLink === "function") {
                                        root.appController.openCommentDeepLink(
                                            root.targetRoomId, root.targetMessageId,
                                            root.targetSpaceId, root.targetPostId,
                                            root.item.title ? String(root.item.title) : ClarityStrings.spacesComments)
                                    }
                                }

                                ClarityButton {
                                    objectName: "activityDetailPrimaryBtn"
                                    visible: root.targetType !== "none"
                                    variant: (root.isSpaceInvitation || root.hasSpaceTarget) ? "secondary" : "primary"
                                    implicitHeight: 38
                                    iconSource: root.primaryActionIcon
                                    text: root.primaryActionLabel
                                    onClicked: {
                                        if (!root.appController) return
                                        const forceBrowser = (root.targetType === "browser")
                                        root.appController.openSelectedNotification(forceBrowser)
                                    }
                                }

                                ClarityButton {
                                    objectName: "activityDetailBrowserBtn"
                                    visible: (root.targetType === "memo" || root.targetType === "whiteboard" || root.isOfficeTarget) && root.hasValidHttpUrl
                                    variant: "secondary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.messageExternalLink
                                    text: ClarityStrings.feedOpenInBrowserAction
                                    onClicked: if (root.appController) root.appController.openSelectedNotification(true)
                                }

                                ClarityButton {
                                    objectName: "activityDetailCopyLinkBtn"
                                    visible: root.hasValidHttpUrl
                                    variant: "secondary"
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.messageLink
                                    text: ClarityStrings.feedCopyLink
                                    onClicked: if (root.appController) root.appController.copyNotificationLink(root.effectiveUrl)
                                }
                            }

                            // Subtle footer with read/unread toggle & domain metadata
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.topMargin: ClarityTokens.space_s4
                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                color: ClarityTokens.separator
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s12

                                ClarityButton {
                                    objectName: "activityDetailToggleReadBtn"
                                    Layout.leftMargin: -ClarityTokens.space_s8
                                    variant: "ghost"
                                    alignLeft: true
                                    implicitHeight: 30
                                    iconSource: root.isRead ? ClarityIcons.navActivity : ClarityIcons.actionCheckDouble
                                    text: root.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead
                                    Accessible.checkable: true
                                    Accessible.checked: root.isRead
                                    onClicked: if (root.appController) root.appController.toggleSelectedNotificationRead()
                                }

                                Item { Layout.fillWidth: true }

                                Text {
                                    visible: root.urlHost.length > 0
                                    text: root.urlHost
                                    color: ClarityTokens.textTertiary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
