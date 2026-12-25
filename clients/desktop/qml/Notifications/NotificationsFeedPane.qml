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

    function targetGlyphIcon(notificationId, hasDoc, docKind, browserUrl, targetSpaceId) {
        if (appController && typeof appController.notificationTargetType === "function") {
            const t = appController.notificationTargetType(notificationId)
            if (t === "memo") return ClarityIcons.docMemo
            if (t === "whiteboard") return ClarityIcons.docWhiteboard
            if (t === "office_sheet") return ClarityIcons.docOfficeSheet
            if (t === "office_slides") return ClarityIcons.docOfficeSlides
            if (t === "office_drawing") return ClarityIcons.docOfficeDrawing
            if (t === "office_text") return ClarityIcons.docOfficeText
            if (t === "pdf") return ClarityIcons.composerFile
            if (t === "chat") return ClarityIcons.navChats
            if (t === "browser") {
                // In-app Space notifications open natively in Spaces Lens — never show an external-link arrow!
                if (targetSpaceId && String(targetSpaceId).length > 0) return ClarityIcons.navSpaces
                return ClarityIcons.messageExternalLink
            }
            return ""
        }
        if (hasDoc) {
            if (docKind === "whiteboard") return ClarityIcons.docWhiteboard
            if (docKind === "office_sheet") return ClarityIcons.docOfficeSheet
            if (docKind === "office_slides") return ClarityIcons.docOfficeSlides
            if (docKind === "office_drawing") return ClarityIcons.docOfficeDrawing
            if (docKind === "office_text") return ClarityIcons.docOfficeText
            if (docKind === "pdf") return ClarityIcons.composerFile
            return ClarityIcons.docMemo
        }
        if (targetSpaceId && String(targetSpaceId).length > 0) return ClarityIcons.navSpaces
        return browserUrl && browserUrl.length > 0 ? ClarityIcons.messageExternalLink : ""
    }

    function sectionLabelForBucket(bucket) {
        if (bucket === "needs_you") return ClarityStrings.activityNeedsYou
        if (bucket === "moved") return ClarityStrings.activityMoved
        if (bucket === "still_open") return ClarityStrings.activityStillOpen
        return ClarityStrings.activityEarlier
    }

    function isListLike(v) {
        return v !== null && v !== undefined && typeof v !== "string" && v.length !== undefined
    }

    function listContains(seq, target) {
        if (!isListLike(seq) || !target) return false
        for (let i = 0; i < seq.length; ++i) {
            if (String(seq[i]) === String(target)) return true
        }
        return false
    }

    function formatGroupSummary(actorNames, totalCount, targetTitle) {
        const names = isListLike(actorNames) ? actorNames : []
        const first = names.length > 0 && String(names[0]).length > 0 ? String(names[0]) : ClarityStrings.appName
        const second = names.length > 1 ? String(names[1]) : ""
        const target = (targetTitle && String(targetTitle).length > 0) ? String(targetTitle) : ClarityStrings.spacesComments
        const count = Number(totalCount || 0)
        if (names.length <= 1) {
            return ClarityStrings.format(ClarityStrings.activityGroupSummarySingleActor, {
                first: first, count: count, target: target
            })
        }
        if (names.length === 2) {
            return ClarityStrings.format(ClarityStrings.activityGroupSummaryTwo, {
                first: first, second: second, count: count, target: target
            })
        }
        if (names.length === 3) {
            return ClarityStrings.format(ClarityStrings.activityGroupSummaryThree, {
                first: first, second: second, count: count, target: target
            })
        }
        return ClarityStrings.format(ClarityStrings.activityGroupSummaryMany, {
            first: first, second: second, others: names.length - 2, count: count, target: target
        })
    }

    readonly property bool hasBriefingModel: Boolean(feedModel && feedModel.briefingEntries !== undefined)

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
                    textFormat: Text.PlainText
                    text: ClarityStrings.navActivity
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

        // Scrollable Compact Activity List (Actionable Finite Briefing when `briefingEntries` is present)
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: briefingListView
                objectName: "activityBriefingList"
                visible: root.hasBriefingModel
                anchors.fill: parent
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s4
                model: root.hasBriefingModel ? root.feedModel.briefingEntries : []
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                // Inline Open Poll card in Activity Needs You (inline select + explicit Submit!)
                header: Item {
                    id: inlinePollHeader
                    readonly property var openPolls: (root.appController && root.appController.activityOpenPolls)
                                                     ? root.appController.activityOpenPolls : []
                    readonly property var firstPollPost: openPolls.length > 0 ? openPolls[0] : null
                    readonly property var pollObj: (firstPollPost && firstPollPost.poll) ? firstPollPost.poll : null
                    readonly property string pollPostId: (firstPollPost && firstPollPost.id) ? String(firstPollPost.id) : ""
                    readonly property bool showInlinePoll:
                        Boolean(pollObj && pollObj.status === "open" &&
                                (!root.feedModel || root.feedModel.filter === "all" || root.feedModel.filter === "unread"))
                    property var selectedIds: []
                    property bool submitting: false

                    readonly property var pollEval: {
                        if (!pollObj || pollObj.status === "closed") {
                            return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
                        }
                        const minC = pollObj.min_choices !== undefined ? Number(pollObj.min_choices) : 1
                        const maxC = pollObj.max_choices !== undefined ? Number(pollObj.max_choices) : 0
                        const allowsMulti = Boolean(pollObj.allows_multiple)
                        if (root.appController && typeof root.appController.evaluatePollSelection === "function") {
                            return root.appController.evaluatePollSelection(minC, maxC, allowsMulti, selectedIds.length)
                        }
                        return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
                    }

                    function toggleOption(oid) {
                        if (!pollObj || pollObj.status === "closed") return
                        const idStr = String(oid)
                        const effMax = pollEval.effectiveMax
                        const next = selectedIds.slice()
                        const idx = next.indexOf(idStr)
                        if (idx >= 0) {
                            next.splice(idx, 1)
                            selectedIds = next
                            return
                        }
                        if (effMax === 1) {
                            selectedIds = [idStr]
                            return
                        }
                        if (effMax > 0 && next.length >= effMax) return
                        next.push(idStr)
                        selectedIds = next
                    }

                    readonly property bool canSubmit:
                        Boolean(pollObj && pollObj.status !== "closed" && !submitting && pollEval.canSubmit)

                    readonly property string pollChoicesHint: {
                        if (!pollObj || pollObj.status === "closed") return ""
                        if (pollEval.hintKind === "exact_one") return ClarityStrings.spacesPollChooseOne
                        if (pollEval.hintKind === "exact_count") {
                            return ClarityStrings.format(ClarityStrings.spacesPollChooseExact, { count: pollEval.effectiveMin })
                        }
                        if (pollEval.hintKind === "range") {
                            return ClarityStrings.format(ClarityStrings.spacesPollChooseRange, {
                                min: pollEval.effectiveMin, max: pollEval.effectiveMax
                            })
                        }
                        return ClarityStrings.format(ClarityStrings.spacesPollChooseAtLeast, { min: pollEval.effectiveMin })
                    }

                    Connections {
                        target: root.appController
                        ignoreUnknownSignals: true
                        function onPollVoteFinished(pid, ok) {
                            if (pid === inlinePollHeader.pollPostId) {
                                inlinePollHeader.submitting = false
                            }
                        }
                    }

                    width: ListView.view ? ListView.view.width : 300
                    height: showInlinePoll ? (inlinePollBox.implicitHeight + ClarityTokens.space_s12) : 0
                    visible: showInlinePoll

                    Rectangle {
                        id: inlinePollBox
                        objectName: "activityInlinePollCard"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: inlinePollCol.implicitHeight + ClarityTokens.space_s20
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.separator

                        ColumnLayout {
                            id: inlinePollCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                ClarityIcon {
                                    iconUrl: ClarityIcons.spacesPoll
                                    size: 13
                                    color: ClarityTokens.accent
                                }

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: (inlinePollHeader.firstPollPost && inlinePollHeader.firstPollPost.space_title)
                                          ? (ClarityStrings.activityNeedsYou + " · " + String(inlinePollHeader.firstPollPost.space_title))
                                          : ClarityStrings.activityNeedsYou
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (inlinePollHeader.firstPollPost && inlinePollHeader.firstPollPost.title)
                                      ? String(inlinePollHeader.firstPollPost.title) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                wrapMode: Text.Wrap
                            }

                            Repeater {
                                model: (inlinePollHeader.pollObj && inlinePollHeader.pollObj.options)
                                       ? inlinePollHeader.pollObj.options : []

                                Rectangle {
                                    required property var modelData
                                    readonly property string oid: modelData.id ? String(modelData.id) : ""
                                    readonly property bool chosen: inlinePollHeader.selectedIds.indexOf(oid) >= 0

                                    objectName: "activityInlinePollOpt_" + oid
                                    Layout.fillWidth: true
                                    implicitHeight: 30
                                    radius: ClarityTokens.radius_r6
                                    color: chosen ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceCanvas
                                    border.width: chosen ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: chosen ? ClarityTokens.accent : ClarityTokens.separator

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: ClarityTokens.space_s8
                                        anchors.rightMargin: ClarityTokens.space_s8
                                        spacing: ClarityTokens.space_s8

                                        Rectangle {
                                            width: 14
                                            height: 14
                                            radius: (inlinePollHeader.pollObj && inlinePollHeader.pollObj.allows_multiple) ? 3 : 7
                                            color: chosen ? ClarityTokens.accent : "transparent"
                                            border.width: 1.5
                                            border.color: chosen ? ClarityTokens.accent : ClarityTokens.textTertiary

                                            ClarityIcon {
                                                visible: chosen
                                                anchors.centerIn: parent
                                                iconUrl: ClarityIcons.actionCheck
                                                size: 9
                                                color: ClarityTokens.textOnAccent
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            textFormat: Text.PlainText
                                            text: modelData.value ? String(modelData.value) : ""
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            elide: Text.ElideRight
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: inlinePollHeader.toggleOption(oid)
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Text {
                                    objectName: "activityInlinePollHint"
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: (inlinePollHeader.pollObj && inlinePollHeader.pollObj.my_votes && inlinePollHeader.pollObj.my_votes.length > 0)
                                          ? ClarityStrings.spacesPollVoted
                                          : inlinePollHeader.pollChoicesHint
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }

                                ClarityButton {
                                    objectName: "activityInlinePollSubmitBtn"
                                    variant: "primary"
                                    implicitHeight: 28
                                    enabled: inlinePollHeader.canSubmit
                                    text: ClarityStrings.spacesPollSubmit
                                    onClicked: if (root.appController && inlinePollHeader.canSubmit) {
                                        inlinePollHeader.submitting = true
                                        root.appController.submitPollVote(inlinePollHeader.pollPostId, inlinePollHeader.selectedIds)
                                    }
                                }
                            }
                        }
                    }
                }

                delegate: Item {
                    id: briefDelegate
                    required property var modelData
                    readonly property string entryType: modelData && modelData.entryType ? String(modelData.entryType) : "item"
                    readonly property string nid: modelData && modelData.notificationId ? String(modelData.notificationId) : ""
                    readonly property bool isSelected: entryType === "item" && root.selectedNotificationId === nid
                    readonly property bool isRead: Boolean(modelData && modelData.isRead)
                    readonly property string reqId: (modelData && modelData.invitationRequestId && String(modelData.invitationRequestId).length > 0)
                                                    ? String(modelData.invitationRequestId)
                                                    : ((modelData && modelData.targetRequestId) ? String(modelData.targetRequestId) : "")
                    readonly property string targetSpaceId: (modelData && modelData.invitationSpaceId && String(modelData.invitationSpaceId).length > 0)
                                                            ? String(modelData.invitationSpaceId)
                                                            : ((modelData && modelData.targetSpaceId) ? String(modelData.targetSpaceId) : "")
                    readonly property bool isSpaceInvitation: Boolean(modelData && modelData.hasInvitationAction)
                    readonly property string acceptVerb: (modelData && modelData.invitationAcceptEvent && String(modelData.invitationAcceptEvent).length > 0)
                                                         ? String(modelData.invitationAcceptEvent) : "ACCEPT"
                    readonly property string declineVerb: (modelData && modelData.invitationRejectEvent && String(modelData.invitationRejectEvent).length > 0)
                                                          ? String(modelData.invitationRejectEvent) : "REJECT"
                    readonly property string trailingIcon: entryType === "item"
                        ? root.targetGlyphIcon(nid, Boolean(modelData.hasDocumentTarget),
                                               modelData.documentKind ? String(modelData.documentKind) : "",
                                               modelData.browserUrl ? String(modelData.browserUrl) : "",
                                               targetSpaceId)
                        : ""

                    readonly property string groupId: modelData && modelData.groupId ? String(modelData.groupId) : ""
                    readonly property bool groupExpanded: Boolean(modelData && modelData.isExpanded)
                    readonly property bool groupSelected: entryType === "group" &&
                        ((modelData.primaryItemId && root.selectedNotificationId === String(modelData.primaryItemId)) ||
                         root.listContains(modelData.itemIds, root.selectedNotificationId))

                    width: ListView.view.width
                    height: entryType === "section"
                            ? 28
                            : (entryType === "caught_up_divider"
                                   ? 36
                                   : (entryType === "group" ? groupCardWrapper.implicitHeight : briefCard.implicitHeight))

                    // Section Header: NEEDS YOU / MOVED / STILL OPEN / EARLIER
                    RowLayout {
                        visible: briefDelegate.entryType === "section"
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s16
                        anchors.rightMargin: ClarityTokens.space_s16
                        spacing: ClarityTokens.space_s8

                        Text {
                            objectName: "activitySection_" + (briefDelegate.modelData && briefDelegate.modelData.bucket ? String(briefDelegate.modelData.bucket) : "")
                            textFormat: Text.PlainText
                            text: root.sectionLabelForBucket(briefDelegate.modelData && briefDelegate.modelData.bucket ? String(briefDelegate.modelData.bucket) : "").toUpperCase()
                            color: (briefDelegate.modelData && briefDelegate.modelData.bucket === "needs_you")
                                   ? ClarityTokens.accent : ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.6
                        }

                        Text {
                            textFormat: Text.PlainText
                            text: briefDelegate.modelData && briefDelegate.modelData.count !== undefined
                                  ? String(briefDelegate.modelData.count) : ""
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }

                        Item { Layout.fillWidth: true }
                    }

                    // Finite Terminator: `✓ That's everything`
                    RowLayout {
                        visible: briefDelegate.entryType === "caught_up_divider"
                        objectName: "activityCaughtUpDivider"
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s16
                        anchors.rightMargin: ClarityTokens.space_s16
                        spacing: ClarityTokens.space_s8

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        Row {
                            spacing: ClarityTokens.space_s4

                            ClarityIcon {
                                anchors.verticalCenter: parent.verticalCenter
                                iconUrl: ClarityIcons.actionCheck
                                size: 12
                                color: ClarityTokens.success
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                textFormat: Text.PlainText
                                text: ClarityStrings.activityAllCaughtUp
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.Medium
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }
                    }

                    // Grouped Activity Reply Card (`WP-M7-1d` Rust `group_activity_briefing_items`)
                    Item {
                        id: groupCardWrapper
                        visible: briefDelegate.entryType === "group"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: groupCard.implicitHeight + (briefDelegate.groupExpanded ? 0 : 4)

                        // Calm stacked card depth hint when collapsed
                        Rectangle {
                            visible: !briefDelegate.groupExpanded
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: ClarityTokens.space_s8
                            anchors.rightMargin: ClarityTokens.space_s8
                            anchors.bottom: parent.bottom
                            height: 10
                            radius: ClarityTokens.radius_r6
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                        }

                        Rectangle {
                            id: groupCard
                            objectName: "activityGroupCard_" + briefDelegate.groupId
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            implicitHeight: groupCol.implicitHeight + ClarityTokens.space_s16
                            radius: ClarityTokens.radius_r10
                            clip: true
                            color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                   ? ClarityTokens.surfaceSelected
                                   : (groupHover.hovered && !briefDelegate.groupExpanded
                                          ? ClarityTokens.surfaceHover
                                          : ClarityTokens.surfaceCanvas)
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: briefDelegate.groupSelected ? ClarityTokens.accent : ClarityTokens.separator

                            HoverHandler { id: groupHover }

                            ColumnLayout {
                                id: groupCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s8
                                spacing: ClarityTokens.space_s8

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Item {
                                        Layout.alignment: Qt.AlignTop
                                        Layout.preferredWidth: ClarityTokens.avatar_message
                                        Layout.preferredHeight: ClarityTokens.avatar_message

                                        readonly property var prim: (briefDelegate.modelData && briefDelegate.modelData.primaryItem)
                                                                    ? briefDelegate.modelData.primaryItem : ({})

                                        ClarityAvatar {
                                            anchors.centerIn: parent
                                            mxcUri: parent.prim.actorAvatarMxc ? String(parent.prim.actorAvatarMxc) : ""
                                            monogram: parent.prim.actorAvatarMonogram ? String(parent.prim.actorAvatarMonogram) : "AL"
                                            colorIndex: parent.prim.actorAvatarColorIndex !== undefined ? parent.prim.actorAvatarColorIndex : 0
                                            size: ClarityTokens.avatar_message
                                            ringColor: briefDelegate.groupSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceCanvas
                                        }

                                        Rectangle {
                                            visible: Number(briefDelegate.modelData && briefDelegate.modelData.unreadCount || 0) > 0
                                            anchors.top: parent.top
                                            anchors.left: parent.left
                                            width: 8
                                            height: 8
                                            radius: 4
                                            color: ClarityTokens.accent
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s8

                                            Rectangle {
                                                visible: Number(briefDelegate.modelData && briefDelegate.modelData.totalCount || 0) >= 2
                                                radius: ClarityTokens.radius_capsule
                                                color: ClarityTokens.surfaceSelected
                                                implicitHeight: 18
                                                implicitWidth: groupBadgeTxt.implicitWidth + ClarityTokens.space_s8

                                                Text {
                                                    id: groupBadgeTxt
                                                    anchors.centerIn: parent
                                                    textFormat: Text.PlainText
                                                    text: String(briefDelegate.modelData && briefDelegate.modelData.totalCount || 0)
                                                    color: ClarityTokens.accentText
                                                    font.pixelSize: ClarityTokens.fontSize_badge
                                                    font.weight: Font.DemiBold
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                textFormat: Text.PlainText
                                                text: (briefDelegate.modelData && briefDelegate.modelData.primaryItem && briefDelegate.modelData.primaryItem.category)
                                                      ? String(briefDelegate.modelData.primaryItem.category) : ClarityStrings.spacesComments
                                                color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                                       ? ClarityTokens.accentText
                                                       : (!briefDelegate.isRead ? ClarityTokens.accent : ClarityTokens.textSecondary)
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                            }

                                            Text {
                                                textFormat: Text.PlainText
                                                text: (briefDelegate.modelData && briefDelegate.modelData.timestampText)
                                                      ? String(briefDelegate.modelData.timestampText) : ""
                                                color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                                       ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                            }
                                        }

                                        Text {
                                            objectName: "activityGroupSummary_" + briefDelegate.groupId
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            textFormat: Text.PlainText
                                            text: briefDelegate.entryType === "group"
                                                  ? root.formatGroupSummary(briefDelegate.modelData.actorNames,
                                                                            briefDelegate.modelData.totalCount,
                                                                            briefDelegate.modelData.targetTitle)
                                                  : ""
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                                            font.weight: briefDelegate.isRead ? Font.Normal : Font.DemiBold
                                            wrapMode: Text.Wrap
                                            maximumLineCount: 4
                                            elide: Text.ElideRight

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: if (root.appController && briefDelegate.modelData && briefDelegate.modelData.primaryItemId) {
                                                    root.appController.selectNotification(String(briefDelegate.modelData.primaryItemId))
                                                }
                                            }
                                        }
                                    }
                                }

                                // Expand/Collapse + Single Mark-All-Read actions (full card width, zero clipping)
                                Flow {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    ClarityButton {
                                        objectName: "activityGroupToggleBtn_" + briefDelegate.groupId
                                        variant: "secondary"
                                        implicitHeight: 26
                                        text: briefDelegate.groupExpanded
                                              ? ClarityStrings.activityGroupCollapse
                                              : ClarityStrings.format(ClarityStrings.activityGroupExpand, {
                                                    count: Number(briefDelegate.modelData && briefDelegate.modelData.totalCount || 0)
                                                })
                                        onClicked: if (root.feedModel && typeof root.feedModel.toggleGroupExpanded === "function") {
                                            root.feedModel.toggleGroupExpanded(briefDelegate.groupId)
                                        }
                                    }

                                    ClarityButton {
                                        objectName: "activityGroupMarkReadBtn_" + briefDelegate.groupId
                                        visible: Number(briefDelegate.modelData && briefDelegate.modelData.unreadCount || 0) > 0
                                        variant: "ghost"
                                        implicitHeight: 26
                                        iconSource: ClarityIcons.actionCheckDouble
                                        text: ClarityStrings.feedMarkRead
                                        onClicked: if (root.appController && typeof root.appController.markNotificationIdsRead === "function" &&
                                                       briefDelegate.modelData && root.isListLike(briefDelegate.modelData.itemIds)) {
                                            const ids = []
                                            for (let i = 0; i < briefDelegate.modelData.itemIds.length; ++i) {
                                                ids.push(String(briefDelegate.modelData.itemIds[i]))
                                            }
                                            root.appController.markNotificationIdsRead(ids)
                                        }
                                    }
                                }

                                // Expanded child items (explicit Text.PlainText on ALL user-derived strings!)
                                ColumnLayout {
                                    objectName: "activityGroupChildren_" + briefDelegate.groupId
                                    visible: briefDelegate.groupExpanded
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s4

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                        color: ClarityTokens.separator
                                    }

                                    Repeater {
                                        model: (briefDelegate.entryType === "group" && briefDelegate.groupExpanded && root.isListLike(briefDelegate.modelData.children))
                                               ? briefDelegate.modelData.children : []

                                        Rectangle {
                                            required property var modelData
                                            readonly property string childId: modelData && modelData.notificationId ? String(modelData.notificationId) : ""
                                            readonly property bool childSelected: root.selectedNotificationId === childId
                                            objectName: "activityGroupChild_" + childId
                                            Layout.fillWidth: true
                                            implicitHeight: childCol.implicitHeight + ClarityTokens.space_s12
                                            radius: ClarityTokens.radius_r6
                                            color: childSelected
                                                   ? ClarityTokens.surfaceSelected
                                                   : (childHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                                            HoverHandler { id: childHover }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: if (root.appController && childId.length > 0) {
                                                    root.appController.selectNotification(childId)
                                                }
                                            }

                                            ColumnLayout {
                                                id: childCol
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.margins: ClarityTokens.space_s8
                                                spacing: 2

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: ClarityTokens.space_s8

                                                    Text {
                                                        Layout.fillWidth: true
                                                        textFormat: Text.PlainText
                                                        text: modelData && modelData.actorName ? String(modelData.actorName) : ""
                                                        color: childSelected ? ClarityTokens.accentText : ClarityTokens.textPrimary
                                                        font.pixelSize: ClarityTokens.fontSize_caption
                                                        font.weight: Font.DemiBold
                                                        elide: Text.ElideRight
                                                    }

                                                    Text {
                                                        textFormat: Text.PlainText
                                                        text: modelData && modelData.timestampText ? String(modelData.timestampText) : ""
                                                        color: childSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                        font.pixelSize: ClarityTokens.fontSize_caption
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    textFormat: Text.PlainText
                                                    text: (modelData && modelData.body && String(modelData.body).length > 0)
                                                          ? String(modelData.body)
                                                          : (modelData && modelData.title ? String(modelData.title) : "")
                                                    color: childSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    wrapMode: Text.Wrap
                                                    maximumLineCount: 2
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Actionable Briefing Card
                    Rectangle {
                        id: briefCard
                        visible: briefDelegate.entryType === "item"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: briefCol.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r10
                        color: briefDelegate.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (briefHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler { id: briefHover }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.appController && briefDelegate.nid.length > 0) {
                                root.appController.selectNotification(briefDelegate.nid)
                            }
                            onDoubleClicked: {
                                if (!root.appController || briefDelegate.nid.length === 0) return
                                root.appController.selectNotification(briefDelegate.nid)
                                const m = briefDelegate.modelData
                                if (m.targetRoomId && String(m.targetRoomId).length > 0 &&
                                    m.targetMessageId && String(m.targetMessageId).length > 0 &&
                                    typeof root.appController.openCommentDeepLink === "function") {
                                    root.appController.openCommentDeepLink(
                                        String(m.targetRoomId), String(m.targetMessageId),
                                        m.targetSpaceId ? String(m.targetSpaceId) : "",
                                        m.targetPostId ? String(m.targetPostId) : "",
                                        m.title ? String(m.title) : ClarityStrings.spacesComments)
                                } else {
                                    root.appController.openSelectedNotification(false)
                                }
                            }
                        }

                        ColumnLayout {
                            id: briefCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Item {
                                    Layout.alignment: Qt.AlignTop
                                    Layout.preferredWidth: ClarityTokens.avatar_message
                                    Layout.preferredHeight: ClarityTokens.avatar_message

                                    ClarityAvatar {
                                        anchors.centerIn: parent
                                        mxcUri: (briefDelegate.modelData && briefDelegate.modelData.actorAvatarMxc) ? String(briefDelegate.modelData.actorAvatarMxc) : ""
                                        monogram: (briefDelegate.modelData && briefDelegate.modelData.actorAvatarMonogram) ? String(briefDelegate.modelData.actorAvatarMonogram) : "AL"
                                        colorIndex: (briefDelegate.modelData && briefDelegate.modelData.actorAvatarColorIndex !== undefined) ? briefDelegate.modelData.actorAvatarColorIndex : 0
                                        size: ClarityTokens.avatar_message
                                        ringColor: briefDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                                    }

                                    Rectangle {
                                        visible: !briefDelegate.isRead
                                        anchors.top: parent.top
                                        anchors.left: parent.left
                                        width: 8
                                        height: 8
                                        radius: 4
                                        color: ClarityTokens.accent
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: ClarityTokens.space_s8

                                        Text {
                                            Layout.fillWidth: true
                                            textFormat: Text.PlainText
                                            text: (briefDelegate.modelData && briefDelegate.modelData.category) ? String(briefDelegate.modelData.category) : ""
                                            color: briefDelegate.isSelected
                                                   ? ClarityTokens.accentText
                                                   : (!briefDelegate.isRead ? ClarityTokens.accent : ClarityTokens.textSecondary)
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: (briefDelegate.isSelected || !briefDelegate.isRead) ? Font.DemiBold : Font.Medium
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            textFormat: Text.PlainText
                                            text: (briefDelegate.modelData && briefDelegate.modelData.timestampText) ? String(briefDelegate.modelData.timestampText) : ""
                                            color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                        }

                                        ClarityIcon {
                                            visible: briefDelegate.trailingIcon.length > 0
                                            iconUrl: briefDelegate.trailingIcon
                                            size: 13
                                            color: briefDelegate.isSelected
                                                   ? ClarityTokens.accentText
                                                   : ClarityTokens.textSecondary
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (briefDelegate.modelData && briefDelegate.modelData.title) ? String(briefDelegate.modelData.title) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                                        font.weight: briefDelegate.isRead ? Font.Normal : Font.DemiBold
                                        wrapMode: Text.Wrap
                                        maximumLineCount: 2
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            // Inline Accept / Decline actions directly on Space invitation cards (exact ACCEPT/REJECT verb)
                            RowLayout {
                                visible: briefDelegate.isSpaceInvitation
                                Layout.fillWidth: true
                                Layout.leftMargin: ClarityTokens.avatar_message + ClarityTokens.space_s8
                                spacing: ClarityTokens.space_s8

                                ClarityButton {
                                    objectName: "briefingAcceptInviteBtn_" + briefDelegate.nid
                                    variant: "primary"
                                    implicitHeight: 28
                                    text: ClarityStrings.activityAcceptInvite
                                    onClicked: if (root.appController && typeof root.appController.respondToSpaceInvitation === "function") {
                                        root.appController.respondToSpaceInvitation(
                                            briefDelegate.reqId, briefDelegate.acceptVerb, briefDelegate.nid)
                                    }
                                }

                                ClarityButton {
                                    objectName: "briefingDeclineInviteBtn_" + briefDelegate.nid
                                    variant: "secondary"
                                    implicitHeight: 28
                                    text: ClarityStrings.activityDeclineInvite
                                    onClicked: if (root.appController && typeof root.appController.respondToSpaceInvitation === "function") {
                                        root.appController.respondToSpaceInvitation(
                                            briefDelegate.reqId, briefDelegate.declineVerb, briefDelegate.nid)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            ListView {
                id: feedListView
                objectName: "notificationsFeedList"
                visible: !root.hasBriefingModel
                anchors.fill: parent
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s2
                model: !root.hasBriefingModel ? root.feedModel : null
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
                                        textFormat: Text.PlainText
                                        text: notifDelegate.category.length > 0
                                              ? notifDelegate.category
                                              : notifDelegate.actorName
                                        color: notifDelegate.isSelected
                                               ? ClarityTokens.accentText
                                               : (!notifDelegate.isRead ? ClarityTokens.accent : ClarityTokens.textSecondary)
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: (notifDelegate.isSelected || !notifDelegate.isRead) ? Font.DemiBold : Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: notifDelegate.timestampText
                                        color: notifDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }

                                    ClarityIcon {
                                        visible: notifDelegate.trailingIcon.length > 0
                                        iconUrl: notifDelegate.trailingIcon
                                        size: 13
                                        color: notifDelegate.isSelected
                                               ? ClarityTokens.accentText
                                               : ClarityTokens.textSecondary
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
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
                                    textFormat: Text.PlainText
                                    text: notifDelegate.body
                                    color: notifDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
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
