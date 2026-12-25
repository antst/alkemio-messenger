import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// WP-M7-1e Activity Detail Canvas (`docs/SPACES-UX-CONCEPT.md` §3.4):
// - Queue Reader header: `Needs you · 2 / 3` + ONE button (`Next` -> becomes `Done` on last item).
// - Live Poll ballot rendered ONLY here when an Activity Poll row is selected (results strictly gated
//   by Rust `shouldShowPollResults` / `shouldShowPollTotal`).
// - Detail CTA order: Item action (`Accept`/`Decline`/`Submit`/doc/chat) -> `Open in <Space>`
//   (filled if no item action, tonal/secondary otherwise; `Open in Space` only if name unknown)
//   -> `Open in browser ↗` inside `⋯` overflow menu (NEVER filled!).
// - Explicit `textFormat: Text.PlainText` on ALL user-derived strings (except XSS-safe `ClarityLinkText`).
Rectangle {
    id: root
    objectName: "activityDetailPane"

    property var appController: null

    readonly property var feedModel: appController ? appController.notifications : null
    readonly property string selectedId: appController ? appController.selectedNotificationId : ""
    readonly property bool isPollSelection: selectedId.startsWith("poll:")
    readonly property var selectedPollPost: (isPollSelection && appController && appController.selectedActivityPoll)
                                            ? appController.selectedActivityPoll : ({})
    readonly property var pollObj: (selectedPollPost && selectedPollPost.poll) ? selectedPollPost.poll : null
    readonly property string selectedPollPostId: (selectedPollPost && selectedPollPost.id) ? String(selectedPollPost.id) : ""
    readonly property bool hasPollSelection: Boolean(isPollSelection && pollObj !== null && selectedPollPostId.length > 0)

    readonly property var item: (!isPollSelection && appController && appController.selectedNotification)
                                ? appController.selectedNotification : ({})
    readonly property bool hasNotifSelection: !isPollSelection && selectedId.length > 0 && item && item.notificationId === selectedId
    readonly property bool hasSelection: hasNotifSelection || hasPollSelection

    readonly property int unreadCount: feedModel ? feedModel.unreadCount : 0
    readonly property string targetType: hasNotifSelection && item.targetType ? String(item.targetType) : "none"
    readonly property string effectiveUrl: hasNotifSelection && item.effectiveUrl ? String(item.effectiveUrl) : ""
    readonly property bool hasValidHttpUrl: Boolean(effectiveUrl && /^https?:\/\/[^\/\s]+/i.test(effectiveUrl))
    readonly property bool isRead: hasNotifSelection ? Boolean(item.isRead) : false
    readonly property bool isOfficeTarget: targetType === "office_text" || targetType === "office_sheet" ||
                                           targetType === "office_slides" || targetType === "office_drawing"
    readonly property bool isPdfTarget: targetType === "pdf"
    readonly property string targetRoomId: (hasNotifSelection && item.targetRoomId) ? String(item.targetRoomId) : ""
    readonly property string targetMessageId: (hasNotifSelection && item.targetMessageId) ? String(item.targetMessageId) : ""
    readonly property string targetSpaceId: {
        if (hasPollSelection && selectedPollPost.space_id) return String(selectedPollPost.space_id)
        if (hasNotifSelection && item.invitationSpaceId && String(item.invitationSpaceId).length > 0) {
            return String(item.invitationSpaceId)
        }
        return (hasNotifSelection && item.targetSpaceId) ? String(item.targetSpaceId) : ""
    }
    readonly property string targetSpaceName: {
        let raw = ""
        if (hasPollSelection && selectedPollPost.space_title) {
            raw = String(selectedPollPost.space_title).trim()
        } else if (hasNotifSelection && item.targetSpaceName) {
            raw = String(item.targetSpaceName).trim()
        }
        return (raw.length > 0 && raw.toLowerCase() !== "spaces") ? raw : ""
    }
    readonly property string targetPostId: {
        if (hasPollSelection) return selectedPollPostId
        return (hasNotifSelection && item.targetPostId) ? String(item.targetPostId) : ""
    }
    readonly property string targetRequestId: (hasNotifSelection && item.invitationRequestId && String(item.invitationRequestId).length > 0)
                                              ? String(item.invitationRequestId)
                                              : ((hasNotifSelection && item.targetRequestId) ? String(item.targetRequestId) : "")
    readonly property bool isSpaceInvitation: Boolean(hasNotifSelection && item.hasInvitationAction)
    readonly property bool hasNativeItemAction:
        Boolean(isSpaceInvitation ||
                targetType === "memo" || targetType === "whiteboard" ||
                isOfficeTarget || isPdfTarget || targetType === "chat")
    readonly property bool hasSpaceTarget: Boolean(hasSelection && targetSpaceId.length > 0)
    readonly property string openInSpaceLabel: targetSpaceName.length > 0
        ? ClarityStrings.format(ClarityStrings.activityOpenInNamedSpace, { space: targetSpaceName })
        : ClarityStrings.spacesOpenInSpace

    readonly property string acceptEventVerb: (hasNotifSelection && item.invitationAcceptEvent && String(item.invitationAcceptEvent).length > 0)
                                              ? String(item.invitationAcceptEvent) : "ACCEPT"
    readonly property string declineEventVerb: (hasNotifSelection && item.invitationRejectEvent && String(item.invitationRejectEvent).length > 0)
                                               ? String(item.invitationRejectEvent) : "REJECT"
    readonly property bool spacesEnabled: Boolean(root.appController && root.appController.experimentalSpacesEnabled)
    readonly property bool hasCommentDeepLink: targetRoomId.length > 0 && targetMessageId.length > 0
    readonly property bool canReplyInApp: spacesEnabled && hasCommentDeepLink
    readonly property bool hasInlineItemAction: Boolean(isSpaceInvitation || canReplyInApp)
    readonly property int queueIndex: (appController && appController.activityQueueIndex !== undefined) ? appController.activityQueueIndex : -1
    readonly property int queueTotal: (appController && appController.activityQueueTotal !== undefined) ? appController.activityQueueTotal : 0
    readonly property bool queueActive: Boolean(
        appController && appController.activityQueueActive !== undefined
        ? appController.activityQueueActive
        : (queueIndex >= 0 && queueTotal > 0))
    readonly property bool queueAtLastItem: queueActive && (queueIndex + 1 >= queueTotal)

    // Poll ballot state (live ballot rendered ONLY here in detail pane!)
    property var selectedPollOptionIds: []
    property bool pollSubmitting: false

    function syncPollSelection() {
        pollSubmitting = false
        if (pollObj && pollObj.my_votes && pollObj.my_votes.length > 0) {
            const copy = []
            for (let i = 0; i < pollObj.my_votes.length; ++i) copy.push(String(pollObj.my_votes[i]))
            selectedPollOptionIds = copy
        } else {
            selectedPollOptionIds = []
        }
    }

    onSelectedIdChanged: syncPollSelection()
    onSelectedPollPostChanged: syncPollSelection()

    readonly property var pollEval: {
        if (!pollObj || pollObj.status === "closed") {
            return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
        }
        const minC = pollObj.min_choices !== undefined ? Number(pollObj.min_choices) : 1
        const maxC = pollObj.max_choices !== undefined ? Number(pollObj.max_choices) : 0
        const allowsMulti = Boolean(pollObj.allows_multiple)
        if (root.appController && typeof root.appController.evaluatePollSelection === "function") {
            return root.appController.evaluatePollSelection(minC, maxC, allowsMulti, selectedPollOptionIds.length)
        }
        return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
    }

    readonly property bool pollHasVoted: Boolean(pollObj && pollObj.my_votes && pollObj.my_votes.length > 0)
    readonly property string pollResultsVisibility: (pollObj && pollObj.results_visibility)
                                                    ? String(pollObj.results_visibility) : "visible"
    readonly property bool pollHasAnyOptionCounts: {
        if (!pollObj || !pollObj.options) return false
        for (let i = 0; i < pollObj.options.length; ++i) {
            const o = pollObj.options[i]
            if (o && ((o.votes !== undefined && o.votes !== null) ||
                      (o.percentage !== undefined && o.percentage !== null))) {
                return true
            }
        }
        return false
    }
    readonly property bool pollShowResults:
        Boolean(pollObj && root.appController && typeof root.appController.shouldShowPollResults === "function"
                ? root.appController.shouldShowPollResults(pollHasVoted, pollResultsVisibility, pollHasAnyOptionCounts)
                : (pollHasAnyOptionCounts && (pollHasVoted || pollResultsVisibility === "visible")))
    readonly property bool pollHasTotal: Boolean(pollObj && pollObj.total_votes !== undefined && pollObj.total_votes !== null)
    readonly property bool pollShowTotal:
        Boolean(pollObj && root.appController && typeof root.appController.shouldShowPollTotal === "function"
                ? root.appController.shouldShowPollTotal(pollHasVoted, pollResultsVisibility, pollHasTotal)
                : (pollHasTotal && (pollHasVoted || pollResultsVisibility !== "hidden")))
    readonly property bool pollCanSubmit:
        Boolean(pollObj && pollObj.status !== "closed" && !pollSubmitting && pollEval.canSubmit)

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

    function togglePollOption(oid) {
        if (!pollObj || pollObj.status === "closed") return
        const idStr = String(oid)
        const effMax = pollEval.effectiveMax
        const next = selectedPollOptionIds.slice()
        const idx = next.indexOf(idStr)
        if (idx >= 0) {
            next.splice(idx, 1)
            selectedPollOptionIds = next
            return
        }
        if (effMax === 1) {
            selectedPollOptionIds = [idStr]
            return
        }
        if (effMax > 0 && next.length >= effMax) return
        next.push(idStr)
        selectedPollOptionIds = next
    }

    Connections {
        target: root.appController
        ignoreUnknownSignals: true
        function onPollVoteFinished(pid, ok) {
            if (pid === root.selectedPollPostId) {
                root.pollSubmitting = false
            }
        }
    }

    readonly property string kindBadgeLabel: {
        if (!hasSelection) return ""
        if (hasPollSelection) return pollHasVoted ? ClarityStrings.spacesPollVoted : ClarityStrings.activityNeedsYou
        if (targetType === "memo") return ClarityStrings.feedKindMemo
        if (targetType === "whiteboard") return ClarityStrings.feedKindWhiteboard
        if (targetType === "office_sheet") return ClarityStrings.officeTypeSheet
        if (targetType === "office_slides") return ClarityStrings.officeTypeSlides
        if (targetType === "office_drawing") return ClarityStrings.officeTypeDrawing
        if (targetType === "office_text") return ClarityStrings.officeTypeText
        if (targetType === "pdf") return ClarityStrings.pdfKindLabel
        if (item.isInvitation) return ClarityStrings.feedKindInvitation
        if (item.isMention) return ClarityStrings.feedKindMention
        if (item.isSpaceUpdate) return ClarityStrings.feedKindSpace
        return item.category && item.category.length > 0 ? String(item.category) : ClarityStrings.feedKindUpdate
    }

    readonly property string kindBadgeIcon: {
        if (hasPollSelection) return ClarityIcons.spacesPoll
        if (targetType === "memo") return ClarityIcons.docMemo
        if (targetType === "whiteboard") return ClarityIcons.docWhiteboard
        if (targetType === "office_sheet") return ClarityIcons.docOfficeSheet
        if (targetType === "office_slides") return ClarityIcons.docOfficeSlides
        if (targetType === "office_drawing") return ClarityIcons.docOfficeDrawing
        if (targetType === "office_text") return ClarityIcons.docOfficeText
        if (targetType === "pdf") return ClarityIcons.composerFile
        if (targetType === "chat") return ClarityIcons.navChats
        if (item.isInvitation) return ClarityIcons.peopleUserPlus
        if (item.isSpaceUpdate) return ClarityIcons.navSpaces
        return ClarityIcons.navActivity
    }

    readonly property string nativeItemActionLabel: {
        if (targetType === "memo") return ClarityStrings.feedOpenMemo
        if (targetType === "whiteboard") return ClarityStrings.feedOpenWhiteboard
        if (isOfficeTarget) return ClarityStrings.officeOpenDocument
        if (isPdfTarget) return ClarityStrings.pdfOpenDocument
        if (targetType === "chat") return ClarityStrings.feedOpenChat
        return ""
    }

    readonly property string nativeItemActionIcon: {
        if (targetType === "memo") return ClarityIcons.docMemo
        if (targetType === "whiteboard") return ClarityIcons.docWhiteboard
        if (isOfficeTarget) return kindBadgeIcon
        if (isPdfTarget) return ClarityIcons.composerFile
        if (targetType === "chat") return ClarityIcons.navChats
        return ""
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

        // 52 px Header Bar: Kind Pill + Queue Reader (`Needs you · 2 / 3` + single `Next`/`Done` button) + `⋯` menu
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s24
                anchors.rightMargin: ClarityTokens.space_s16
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
                            color: ClarityTokens.accentText
                        }

                        Text {
                            objectName: "activityDetailKindBadge"
                            anchors.verticalCenter: parent.verticalCenter
                            textFormat: Text.PlainText
                            text: root.kindBadgeLabel
                            color: ClarityTokens.accentText
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                // Calm Queue Reader (`§3.4` + Blocker #4): visible ONLY when current item is in the active
                // queue snapshot; includes Back button + `Needs you · k / N` + single `Next` / `Done` button!
                RowLayout {
                    visible: root.queueActive
                    objectName: "activityQueueReaderBar"
                    spacing: ClarityTokens.space_s8

                    ClarityButton {
                        objectName: "activityQueueBackBtn"
                        variant: "icon"
                        implicitWidth: 28
                        implicitHeight: 28
                        iconSource: ClarityIcons.actionChevronLeft
                        accessibleLabel: ClarityStrings.spacesCmdJourneyBack
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.spacesCmdJourneyBack + " (Esc)"
                        onClicked: if (root.appController) root.appController.clearNotificationSelection()
                    }

                    Text {
                        objectName: "activityQueueCounterText"
                        textFormat: Text.PlainText
                        text: ClarityStrings.format(ClarityStrings.activityQueueHeader, {
                            current: root.queueIndex + 1,
                            total: root.queueTotal
                        })
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }

                    ClarityButton {
                        objectName: "activityQueueNextBtn"
                        variant: root.queueAtLastItem ? "primary" : "secondary"
                        implicitHeight: 28
                        text: root.queueAtLastItem
                              ? ClarityStrings.activityQueueDone
                              : ClarityStrings.activityQueueNext
                        onClicked: {
                            if (!root.appController) return
                            if (root.queueAtLastItem) {
                                if (typeof root.appController.activityQueueDone === "function") {
                                    root.appController.activityQueueDone()
                                }
                            } else if (typeof root.appController.activityQueueNext === "function") {
                                root.appController.activityQueueNext()
                            }
                        }
                    }
                }

                // Overflow menu (`Open in browser ↗` NEVER filled, Copy link, Mark read/unread)
                ClarityButton {
                    id: detailOverflowBtn
                    objectName: "activityDetailMoreBtn"
                    visible: root.hasNotifSelection
                    variant: "icon"
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.timelineMoreActions
                    onClicked: detailOverflowMenu.popup(0, height + 2)

                    Menu {
                        id: detailOverflowMenu
                        objectName: "activityDetailOverflowMenu"

                        MenuItem {
                            objectName: "activityDetailBrowserMenuItem"
                            visible: root.hasValidHttpUrl
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.feedOpenInBrowserAction + " ↗"
                            onTriggered: if (root.appController) root.appController.openSelectedNotification(true)
                        }

                        MenuItem {
                            objectName: "activityDetailCopyLinkMenuItem"
                            visible: root.hasValidHttpUrl
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.feedCopyLink
                            onTriggered: if (root.appController) root.appController.copyNotificationLink(root.effectiveUrl)
                        }

                        MenuSeparator {
                            visible: root.hasValidHttpUrl
                            height: visible ? implicitHeight : 0
                        }

                        MenuItem {
                            objectName: "activityDetailToggleReadMenuItem"
                            text: root.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead
                            onTriggered: if (root.appController) root.appController.toggleSelectedNotificationRead()
                        }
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

        // Body Canvas: Empty state OR Live Poll Card OR Notification Detail Card
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            // State A: Calm empty state (no selection)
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
                    textFormat: Text.PlainText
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
                    textFormat: Text.PlainText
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
                        textFormat: Text.PlainText
                        text: root.unreadSummaryText
                        color: ClarityTokens.accent
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                    }
                }
            }

            // State B: Selected Activity Poll Ballot Card (live ballot ONLY here, NEVER in sidebar!)
            Flickable {
                visible: root.hasPollSelection
                objectName: "activityDetailPollScroll"
                anchors.fill: parent
                clip: true
                contentWidth: width
                contentHeight: pollDetailCenter.implicitHeight + ClarityTokens.space_s32 * 2
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                Item {
                    id: pollDetailCenter
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: ClarityTokens.space_s32
                    width: Math.min(680, Math.max(280, parent.width - ClarityTokens.space_s32 * 2))
                    implicitHeight: pollDetailCard.implicitHeight
                    height: implicitHeight

                    Rectangle {
                        id: pollDetailCard
                        objectName: "activityDetailPollCard"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        implicitHeight: pollDetailInner.implicitHeight + ClarityTokens.space_s24 * 2
                        height: implicitHeight
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.separator

                        ColumnLayout {
                            id: pollDetailInner
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s24
                            spacing: ClarityTokens.space_s16

                            Text {
                                visible: root.targetSpaceName.length > 0
                                textFormat: Text.PlainText
                                text: root.targetSpaceName
                                color: ClarityTokens.accent
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (root.pollObj && root.pollObj.question)
                                      ? String(root.pollObj.question)
                                      : ((root.selectedPollPost && root.selectedPollPost.title) ? String(root.selectedPollPost.title) : "")
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                                wrapMode: Text.Wrap
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: (root.pollObj && root.pollObj.options) ? root.pollObj.options : []

                                    Rectangle {
                                        required property var modelData
                                        readonly property string optId: modelData.id ? String(modelData.id) : ""
                                        readonly property bool isChosen: root.selectedPollOptionIds.indexOf(optId) >= 0
                                        readonly property bool hasPct: modelData.percentage !== undefined && modelData.percentage !== null
                                        readonly property bool hasVotes: modelData.votes !== undefined && modelData.votes !== null
                                        readonly property int pct: hasPct ? Number(modelData.percentage) : 0
                                        readonly property string resultLabel: {
                                            if (hasPct && hasVotes) return String(pct) + "% (" + String(modelData.votes) + ")"
                                            if (hasPct) return String(pct) + "%"
                                            if (hasVotes) return "(" + String(modelData.votes) + ")"
                                            return ""
                                        }

                                        objectName: "activityDetailPollOpt_" + optId
                                        Accessible.role: Accessible.CheckBox
                                        Accessible.name: modelData.value ? String(modelData.value) : ""
                                        Accessible.checked: isChosen
                                        Layout.fillWidth: true
                                        implicitHeight: 44
                                        radius: ClarityTokens.radius_r6
                                        color: isChosen ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceCanvas
                                        border.width: isChosen ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                        border.color: isChosen ? ClarityTokens.accent : ClarityTokens.separator
                                        clip: true

                                        Rectangle {
                                            visible: root.pollShowResults && hasPct && pct > 0
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            width: parent.width * Math.min(100, Math.max(0, pct)) / 100.0
                                            color: Qt.rgba(ClarityTokens.accent.r, ClarityTokens.accent.g, ClarityTokens.accent.b, 0.12)
                                        }

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: ClarityTokens.space_s12
                                            anchors.rightMargin: ClarityTokens.space_s12
                                            spacing: ClarityTokens.space_s8

                                            Rectangle {
                                                width: 16
                                                height: 16
                                                radius: (root.pollObj && root.pollObj.allows_multiple) ? 4 : 8
                                                color: isChosen ? ClarityTokens.accent : "transparent"
                                                border.width: 1.5
                                                border.color: isChosen ? ClarityTokens.accent : ClarityTokens.textTertiary

                                                ClarityIcon {
                                                    visible: isChosen
                                                    anchors.centerIn: parent
                                                    iconUrl: ClarityIcons.actionCheck
                                                    size: 10
                                                    color: ClarityTokens.textOnAccent
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                textFormat: Text.PlainText
                                                text: modelData.value ? String(modelData.value) : ""
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_secondary
                                                font.weight: isChosen ? Font.DemiBold : Font.Normal
                                                elide: Text.ElideRight
                                            }

                                            Text {
                                                visible: root.pollShowResults && resultLabel.length > 0
                                                textFormat: Text.PlainText
                                                text: resultLabel
                                                color: isChosen ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: isChosen ? Font.Medium : Font.Normal
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.togglePollOption(optId)
                                        }
                                    }
                                }
                            }

                            Text {
                                objectName: "activityDetailPollMeta"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: {
                                    if (!root.pollObj) return ""
                                    if (root.pollObj.status === "closed") return ClarityStrings.spacesPollClosed
                                    const parts = []
                                    if (root.pollChoicesHint.length > 0) parts.push(root.pollChoicesHint)
                                    if (root.pollHasVoted) parts.push(ClarityStrings.spacesPollVoted)
                                    if (!root.pollShowResults && !root.pollHasVoted) {
                                        parts.push(ClarityStrings.spacesPollResultsHidden)
                                    }
                                    if (root.pollShowTotal && root.pollHasTotal) {
                                        const vc = Number(root.pollObj.total_votes)
                                        parts.push(vc === 1
                                                   ? ClarityStrings.spacesPollVotesOne
                                                   : ClarityStrings.format(ClarityStrings.spacesPollVotesMany, { count: vc }))
                                    }
                                    return parts.join(" · ")
                                }
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                            }

                            // CTA order: Submit (Item action, filled) -> Open in <Space> (secondary)
                            Flow {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                ClarityButton {
                                    objectName: "activityDetailPollSubmitBtn"
                                    visible: root.pollObj && root.pollObj.status !== "closed"
                                    variant: "primary"
                                    implicitHeight: 38
                                    enabled: root.pollCanSubmit
                                    text: ClarityStrings.spacesPollSubmit
                                    onClicked: if (root.appController && root.pollCanSubmit) {
                                        root.pollSubmitting = true
                                        root.appController.submitPollVote(root.selectedPollPostId, root.selectedPollOptionIds)
                                    }
                                }

                                ClarityButton {
                                    objectName: "activityDetailPollOpenSpaceBtn"
                                    visible: root.hasSpaceTarget
                                    variant: "secondary"
                                    active: true
                                    implicitHeight: 38
                                    iconSource: root.spacesEnabled
                                                ? ClarityIcons.navSpaces
                                                : ClarityIcons.messageExternalLink
                                    text: root.spacesEnabled
                                          ? root.openInSpaceLabel
                                          : ClarityStrings.spacesOpenInBrowser
                                    onClicked: if (root.appController) {
                                        if (root.appController.experimentalSpacesEnabled) {
                                            if (typeof root.appController.openSpaceFromNotification === "function") {
                                                root.appController.openSpaceFromNotification(
                                                    root.targetSpaceId, root.targetPostId, root.selectedId)
                                            }
                                        } else if (root.hasValidHttpUrl && typeof root.appController.openExternalUrl === "function") {
                                            root.appController.openExternalUrl(root.effectiveUrl)
                                        } else if (typeof root.appController.openSpaceFromNotification === "function") {
                                            root.appController.openSpaceFromNotification(
                                                root.targetSpaceId, root.targetPostId, root.selectedId)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // State C: Selected notification detail card (centered 680 px max measure)
            Flickable {
                id: detailScroll
                visible: root.hasNotifSelection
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
                        Accessible.name: root.item.title ? String(root.item.title) : ClarityStrings.feedTitle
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

                            // Card Header: Actor avatar, name, Space context, timestamp
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s12

                                ClarityAvatar {
                                    Layout.alignment: Qt.AlignVCenter
                                    mxcUri: root.item.actorAvatarMxc ? String(root.item.actorAvatarMxc) : ""
                                    monogram: (root.item.actorAvatarMonogram && String(root.item.actorAvatarMonogram).length > 0)
                                              ? String(root.item.actorAvatarMonogram) : "AL"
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
                                        text: (root.item.actorName && String(root.item.actorName).length > 0)
                                              ? String(root.item.actorName)
                                              : root.kindBadgeLabel
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: {
                                            const parts = []
                                            if (root.targetSpaceName.length > 0) parts.push(root.targetSpaceName)
                                            const ts = root.item.fullTimestampText && String(root.item.fullTimestampText).length > 0
                                                       ? String(root.item.fullTimestampText)
                                                       : (root.item.timestampText ? String(root.item.timestampText) : "")
                                            if (ts.length > 0) parts.push(ts)
                                            return parts.join(" · ")
                                        }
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
                                            color: ClarityTokens.accentText
                                        }

                                        Text {
                                            objectName: "activityDetailReadStatusText"
                                            anchors.verticalCenter: parent.verticalCenter
                                            textFormat: Text.PlainText
                                            text: root.isRead ? ClarityStrings.feedStatusRead : ClarityStrings.feedStatusUnread
                                            color: root.isRead
                                                   ? ClarityTokens.textSecondary
                                                   : ClarityTokens.accentText
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }
                            }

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
                                text: root.item.title ? String(root.item.title) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                                wrapMode: Text.Wrap
                                lineHeight: 1.3
                            }

                            // Notification Body (clickable autolinks via XSS-safe ClarityLinkText)
                            ClarityLinkText {
                                objectName: "activityDetailBody"
                                visible: Boolean(root.item.body && String(root.item.body).length > 0)
                                Layout.fillWidth: true
                                plainText: root.item.body ? String(root.item.body) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_body
                                lineHeight: 1.48
                                onLinkClicked: (url) => {
                                    if (root.appController && typeof root.appController.openLink === "function") {
                                        root.appController.openLink(url)
                                    }
                                }
                            }

                            // Detail CTA Order (§3.4):
                            // 1) Item action (Accept/Decline, Reply/Comments, Open Memo/Whiteboard/PDF/Office/Chat)
                            // 2) `Open in <Space>` (filled if no item action; tonal/secondary otherwise; `Open in Space` fallback)
                            // 3) `Open in browser ↗` lives in header `⋯` overflow menu (NEVER filled!)
                            Flow {
                                Layout.fillWidth: true
                                Layout.topMargin: ClarityTokens.space_s4
                                spacing: ClarityTokens.space_s8

                                // 1a. Inline Accept / Decline for Space Invitations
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

                                // 1b. Native Document / Chat item action (tonal when paired with `Open in <Space>` primary, or primary when no Space target)
                                ClarityButton {
                                    objectName: "activityDetailPrimaryBtn"
                                    visible: !root.isSpaceInvitation && root.nativeItemActionLabel.length > 0
                                    variant: "primary"
                                    implicitHeight: 38
                                    iconSource: root.nativeItemActionIcon
                                    text: root.nativeItemActionLabel
                                    onClicked: if (root.appController) root.appController.openSelectedNotification(false)
                                }

                                // 1c. Exact Comment Deep-Link (`Reply` per `§3.4` & Rust `resolveActivityOpenTarget`)
                                // Shown ONLY when Experimental Spaces is enabled (Qt Comments lives inside SpaceWorkCanvas).
                                ClarityButton {
                                    objectName: "activityDetailCommentDeepLinkBtn"
                                    visible: root.canReplyInApp
                                    variant: root.hasNativeItemAction ? "secondary" : "primary"
                                    active: root.hasNativeItemAction
                                    implicitHeight: 38
                                    iconSource: ClarityIcons.messageReply
                                    text: ClarityStrings.timelineReply
                                    onClicked: if (root.appController && typeof root.appController.openCommentDeepLink === "function") {
                                        root.appController.openCommentDeepLink(
                                            root.targetRoomId, root.targetMessageId,
                                            root.targetSpaceId, root.targetPostId,
                                            root.item.title ? String(root.item.title) : ClarityStrings.spacesComments)
                                    }
                                }

                                // 2. `Open in <Space>` (when Spaces ON) OR single clean `Open in browser` (when Spaces OFF).
                                ClarityButton {
                                    objectName: "activityDetailOpenSpaceBtn"
                                    visible: !root.isSpaceInvitation && (root.spacesEnabled
                                             ? root.hasSpaceTarget
                                             : (root.hasSpaceTarget || (!root.hasNativeItemAction && root.hasValidHttpUrl)))
                                    variant: (root.hasInlineItemAction || root.hasNativeItemAction) ? "secondary" : "primary"
                                    active: root.hasInlineItemAction || root.hasNativeItemAction
                                    implicitHeight: 38
                                    iconSource: root.spacesEnabled
                                                ? ClarityIcons.navSpaces
                                                : ClarityIcons.messageExternalLink
                                    text: root.spacesEnabled
                                          ? root.openInSpaceLabel
                                          : ClarityStrings.spacesOpenInBrowser
                                    onClicked: if (root.appController) {
                                        if (root.spacesEnabled) {
                                            if (typeof root.appController.openSpaceFromNotification === "function") {
                                                root.appController.openSpaceFromNotification(
                                                    root.targetSpaceId, root.targetPostId, root.selectedId)
                                            }
                                        } else if (root.hasValidHttpUrl && typeof root.appController.openExternalUrl === "function") {
                                            if (root.selectedId.length > 0 && !root.isPollSelection &&
                                                typeof root.appController.markNotificationRead === "function") {
                                                root.appController.markNotificationRead(root.selectedId)
                                            }
                                            root.appController.openExternalUrl(root.effectiveUrl)
                                        } else if (typeof root.appController.openSpaceFromNotification === "function") {
                                            root.appController.openSpaceFromNotification(
                                                root.targetSpaceId, root.targetPostId, root.selectedId)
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
