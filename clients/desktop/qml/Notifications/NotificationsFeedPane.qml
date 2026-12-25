import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// WP-M7-1e Calm Finite Activity Briefing Sidebar (`docs/SPACES-UX-CONCEPT.md` §3.4):
// - Quiet header: `Activity`, subtitle `Since yesterday · N Spaces`, search & `⋯` menu
//   (`Show`: Everything / Mentions / Invitations / Unread only; `Mark all as read`).
// - Active non-default filter appears as a single removable chip (`Mentions ×`).
// - Polls live INSIDE `Needs you` (live ballot rendered ONLY in `ActivityDetailPane.qml`).
// - Subject-first collapsed cards: up to 3 overlapped avatars (+N), Line 1 `<Work title> · N new` + time,
//   Line 2 `<Real Space name> · <reason>` (Space name ≤40% width, never generic "Spaces").
// - No inline buttons on collapsed group cards (tap opens mention-first primary item; trailing chevron expands).
// - Expanded group shows up to 5 compact 1-line child rows (`Author · excerpt · time`) + `+N more in Discussion ›`.
// - Finish line: `✓ That's everything`, then one quiet line `Still open (n) · Earlier ›`.
// - `Earlier ›` replaces briefing list with Earlier view + Back button so briefing stays finite.
// - Explicit `textFormat: Text.PlainText` on ALL user-derived strings.
Rectangle {
    id: root
    objectName: "notificationsFeedPane"

    property var appController: null
    property bool searchOpen: false

    readonly property var feedModel: appController ? appController.notifications : null
    readonly property string selectedNotificationId: appController ? appController.selectedNotificationId : ""
    readonly property string currentFilter: (feedModel && feedModel.filter) ? String(feedModel.filter) : "all"
    readonly property bool earlierMode: Boolean(feedModel && feedModel.earlierMode)
    readonly property int distinctSpaceCount: (feedModel && feedModel.distinctSpaceCount !== undefined)
                                              ? Number(feedModel.distinctSpaceCount) : 0
    readonly property bool hasBriefingModel: Boolean(feedModel && feedModel.briefingEntries !== undefined)

    readonly property string headerSubtitle: {
        const sinceTxt = ClarityStrings.activitySinceYesterday
        if (distinctSpaceCount === 1) {
            return ClarityStrings.format(ClarityStrings.activitySinceSpacesOne, { since: sinceTxt })
        }
        if (distinctSpaceCount > 1) {
            return ClarityStrings.format(ClarityStrings.activitySinceSpacesMany, {
                since: sinceTxt, count: distinctSpaceCount
            })
        }
        return sinceTxt.charAt(0).toUpperCase() + sinceTxt.slice(1)
    }

    readonly property string activeFilterLabel: {
        if (currentFilter === "mentions") return ClarityStrings.feedTabMentions
        if (currentFilter === "invitations") return ClarityStrings.feedTabInvitations
        if (currentFilter === "unread") return ClarityStrings.activityFilterUnreadOnly
        return ""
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

    function firstNameOf(fullName) {
        const s = fullName ? String(fullName).trim() : ""
        if (s.length === 0) return ""
        const sp = s.indexOf(" ")
        return sp > 0 ? s.substring(0, sp) : s
    }

    // Subject-first title (`docs/SPACES-UX-CONCEPT.md` §3.4 & V2):
    // - Invitations lead with the target Space name (NEVER actor-first `"Sofia Morales invited…"`!).
    // - Documents lead with `documentTitle`.
    // - Legacy `"Actor · Title"` titles strip the leading actor prefix.
    function subjectTitleForItem(m) {
        if (!m) return ""
        const kindLc = m.kind ? String(m.kind).toLowerCase() : ""
        const isInv = Boolean(m.hasInvitationAction) || kindLc === "invitation_received" || kindLc === "vc_invited"
        const sn = resolvedSpaceName(m)
        if (isInv && sn.length > 0) {
            return sn
        }
        if (m.documentTitle && String(m.documentTitle).trim().length > 0) {
            return String(m.documentTitle).trim()
        }
        const raw = m.title ? String(m.title).trim() : ""
        const actor = m.actorName ? String(m.actorName).trim() : ""
        if (actor.length > 0 && raw.startsWith(actor + " · ")) {
            return raw.substring((actor + " · ").length).trim()
        }
        return raw
    }

    function formatGroupReason(reasonKind, reasonActor, reasonExcerpt, totalCount) {
        const actor = firstNameOf(reasonActor) || (reasonActor ? String(reasonActor).trim() : "")
        const excerpt = reasonExcerpt ? String(reasonExcerpt).trim() : ""
        if (reasonKind === "mention" && actor.length > 0) {
            if (excerpt.length > 0) {
                return ClarityStrings.format(ClarityStrings.activityGroupReasonMentioned, {
                    actor: actor, excerpt: excerpt
                })
            }
            return actor + " · " + ClarityStrings.feedKindMention
        }
        if (reasonKind === "reply" && actor.length > 0) {
            if (excerpt.length > 0) {
                return ClarityStrings.format(ClarityStrings.activityGroupReasonReplied, {
                    actor: actor, excerpt: excerpt
                })
            }
            return actor + " · " + ClarityStrings.timelineReply
        }
        if (reasonKind === "comments_on_response") {
            return ClarityStrings.format(ClarityStrings.activityGroupReasonCommentsOnResponse, {
                count: Number(totalCount || 0)
            })
        }
        if (actor.length > 0 && excerpt.length > 0) {
            return ClarityStrings.format(ClarityStrings.activityGroupReasonLatest, {
                actor: actor, excerpt: excerpt
            })
        }
        return excerpt.length > 0 ? excerpt : actor
    }

    function formatSingleReason(m) {
        if (!m) return ""
        const kindLc = m.kind ? String(m.kind).toLowerCase() : ""
        const isInv = Boolean(m.hasInvitationAction) || kindLc === "invitation_received" || kindLc === "vc_invited"
        if (isInv) {
            const fullActor = m.actorName ? String(m.actorName).trim() : ""
            const bodyTxt = m.body ? String(m.body).trim() : ""
            if (fullActor.length > 0 && bodyTxt.length > 0) {
                return fullActor + " · " + ClarityStrings.feedKindInvitation + " · " + bodyTxt
            }
            if (fullActor.length > 0) {
                return fullActor + " · " + ClarityStrings.feedKindInvitation
            }
            return ClarityStrings.feedKindInvitation
        }
        const rk = m.reasonKind ? String(m.reasonKind) : ""
        const ra = m.reasonActor ? String(m.reasonActor) : (m.actorName ? String(m.actorName) : "")
        const re = m.reasonExcerpt ? String(m.reasonExcerpt) : (m.body ? String(m.body) : "")
        if (rk.length > 0) {
            return formatGroupReason(rk, ra, re, 1)
        }
        const actor = firstNameOf(ra)
        const excerpt = re.trim()
        if (kindLc.indexOf("mention") >= 0 && actor.length > 0) {
            if (excerpt.length > 0) {
                return ClarityStrings.format(ClarityStrings.activityGroupReasonMentioned, {
                    actor: actor, excerpt: excerpt
                })
            }
            return actor + " · " + ClarityStrings.feedKindMention
        }
        if (actor.length > 0 && excerpt.length > 0) {
            return ClarityStrings.format(ClarityStrings.activityGroupReasonLatest, {
                actor: actor, excerpt: excerpt
            })
        }
        return excerpt.length > 0 ? excerpt : actor
    }

    function formatNewCountSuffix(count) {
        return ClarityStrings.format(ClarityStrings.activityGroupNewCount, {
            title: "", count: Number(count || 0)
        }).trim()
    }

    function resolvedSpaceName(m) {
        if (!m) return ""
        const sn = m.targetSpaceName ? String(m.targetSpaceName).trim() : ""
        // Never fall back to generic "Spaces"!
        if (sn.length > 0 && sn.toLowerCase() !== "spaces") return sn
        return ""
    }

    function openGroupInDiscussion(m) {
        if (!root.appController || !m) return
        const prim = m.primaryItem || ({})
        const rid = prim.targetRoomId ? String(prim.targetRoomId) : ""
        const mid = prim.targetMessageId ? String(prim.targetMessageId) : ""
        const sid = m.targetSpaceId ? String(m.targetSpaceId) : (prim.targetSpaceId ? String(prim.targetSpaceId) : "")
        const pid = m.targetPostId ? String(m.targetPostId) : (prim.targetPostId ? String(prim.targetPostId) : "")
        const title = m.targetTitle ? String(m.targetTitle) : ClarityStrings.spacesComments
        if (rid.length > 0 && mid.length > 0 && typeof root.appController.openCommentDeepLink === "function") {
            root.appController.openCommentDeepLink(rid, mid, sid, pid, title)
        } else if (sid.length > 0 && typeof root.appController.openSpaceFromNotification === "function") {
            root.appController.openSpaceFromNotification(sid, pid, m.primaryItemId ? String(m.primaryItemId) : "")
        }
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

        // Calm Header: `Activity` + `Since yesterday · N Spaces` + Search + `⋯` menu (or `‹ Activity · Earlier`)
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.earlierMode ? ClarityTokens.layout_headerHeight : 58

            // Normal Briefing Header
            RowLayout {
                visible: !root.earlierMode
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 1

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.navActivity
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        elide: Text.ElideRight
                    }

                    Text {
                        objectName: "activityHeaderSubtitle"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.headerSubtitle
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        elide: Text.ElideRight
                    }
                }

                ClarityButton {
                    objectName: "activitySearchToggleBtn"
                    variant: "icon"
                    active: root.searchOpen || Boolean(root.feedModel && root.feedModel.searchQuery && root.feedModel.searchQuery.length > 0)
                    iconSource: ClarityIcons.actionSearch
                    accessibleLabel: ClarityStrings.chatlistSearchPlaceholder
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.chatlistSearchPlaceholder
                    onClicked: {
                        root.searchOpen = !root.searchOpen
                        if (root.searchOpen) {
                            activitySearchInput.forceActiveFocus()
                        } else if (root.feedModel && root.feedModel.searchQuery !== undefined) {
                            root.feedModel.searchQuery = ""
                        }
                    }
                }

                ClarityButton {
                    id: activityMoreBtn
                    objectName: "activityMoreMenuBtn"
                    variant: "icon"
                    iconSource: ClarityIcons.actionMore
                    accessibleLabel: ClarityStrings.timelineMoreActions
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.timelineMoreActions
                    onClicked: activityOverflowMenu.popup(0, height + 2)

                    Menu {
                        id: activityOverflowMenu
                        objectName: "activityOverflowMenu"

                        MenuItem {
                            enabled: false
                            text: ClarityStrings.activityFilterShow
                            contentItem: Text {
                                textFormat: Text.PlainText
                                text: parent.text.toUpperCase()
                                color: ClarityTokens.textSecondary
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                                font.letterSpacing: 0.5
                                verticalAlignment: Text.AlignVCenter
                            }
                        }

                        MenuItem {
                            objectName: "activityMenuFilterAll"
                            text: (root.currentFilter === "all" ? "✓ " : "    ") + ClarityStrings.activityFilterEverything
                            onTriggered: if (root.feedModel) root.feedModel.filter = "all"
                        }

                        MenuItem {
                            objectName: "activityMenuFilterMentions"
                            text: (root.currentFilter === "mentions" ? "✓ " : "    ") + ClarityStrings.feedTabMentions
                            onTriggered: if (root.feedModel) root.feedModel.filter = "mentions"
                        }

                        MenuItem {
                            objectName: "activityMenuFilterInvitations"
                            text: (root.currentFilter === "invitations" ? "✓ " : "    ") + ClarityStrings.feedTabInvitations
                            onTriggered: if (root.feedModel) root.feedModel.filter = "invitations"
                        }

                        MenuItem {
                            objectName: "activityMenuFilterUnread"
                            text: (root.currentFilter === "unread" ? "✓ " : "    ") + ClarityStrings.activityFilterUnreadOnly
                            onTriggered: if (root.feedModel) root.feedModel.filter = "unread"
                        }

                        MenuSeparator {}

                        MenuItem {
                            objectName: "activityMenuMarkAllRead"
                            enabled: Boolean(root.feedModel && root.feedModel.unreadCount > 0)
                            text: ClarityStrings.feedMarkAllRead
                            onTriggered: if (root.appController) root.appController.markAllNotificationsRead()
                        }
                    }
                }
            }

            // Earlier Sub-View Back Header (`‹ Activity · Earlier`)
            RowLayout {
                visible: root.earlierMode
                objectName: "activityEarlierHeader"
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                ClarityButton {
                    objectName: "activityEarlierBackBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    iconSource: ClarityIcons.actionChevronLeft
                    accessibleLabel: ClarityStrings.navActivity
                    onClicked: if (root.feedModel) root.feedModel.earlierMode = false
                }

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.navActivity + " · " + ClarityStrings.activityEarlier
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_title
                    elide: Text.ElideRight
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

        // Expandable inline search field (only when toggled open)
        Item {
            visible: root.searchOpen && !root.earlierMode
            Layout.fillWidth: true
            Layout.preferredHeight: 42

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                TextField {
                    id: activitySearchInput
                    objectName: "activitySearchInput"
                    Layout.fillWidth: true
                    Layout.preferredHeight: 30
                    placeholderText: ClarityStrings.chatlistSearchPlaceholder + "…"
                    text: (root.feedModel && root.feedModel.searchQuery) ? String(root.feedModel.searchQuery) : ""
                    color: ClarityTokens.textPrimary
                    placeholderTextColor: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    leftPadding: ClarityTokens.space_s8
                    rightPadding: ClarityTokens.space_s8
                    onTextChanged: if (root.feedModel && root.feedModel.searchQuery !== undefined) {
                        root.feedModel.searchQuery = text
                    }
                    Keys.onEscapePressed: {
                        root.searchOpen = false
                        if (root.feedModel && root.feedModel.searchQuery !== undefined) {
                            root.feedModel.searchQuery = ""
                        }
                    }
                    background: Rectangle {
                        radius: ClarityTokens.radius_r6
                        color: ClarityTokens.surfaceRaised
                        border.width: activitySearchInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                        border.color: activitySearchInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                    }
                }

                ClarityButton {
                    variant: "icon"
                    implicitWidth: 26
                    implicitHeight: 26
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: {
                        root.searchOpen = false
                        if (root.feedModel && root.feedModel.searchQuery !== undefined) {
                            root.feedModel.searchQuery = ""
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

        // Removable Active Filter Chip (ONLY shown when a non-default filter is active via `⋯` menu)
        Item {
            visible: !root.earlierMode && root.activeFilterLabel.length > 0
            objectName: "activityActiveFilterBar"
            Layout.fillWidth: true
            Layout.preferredHeight: 36

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                Rectangle {
                    objectName: "activityActiveFilterChip"
                    Accessible.role: Accessible.Button
                    Accessible.name: root.activeFilterLabel + ", " + ClarityStrings.inspectorClose
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceSelected
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.accent
                    implicitHeight: 24
                    implicitWidth: filterChipRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: filterChipRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s4

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            textFormat: Text.PlainText
                            text: root.activeFilterLabel
                            color: ClarityTokens.accentText
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.actionClose
                            size: 11
                            color: ClarityTokens.accentText
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.feedModel) root.feedModel.filter = "all"
                    }
                }

                Item { Layout.fillWidth: true }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // Scrollable Calm Finite Activity Briefing (or Earlier list when `earlierMode` is active)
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
                model: root.hasBriefingModel
                       ? (root.earlierMode ? root.feedModel.earlierEntries : root.feedModel.briefingEntries)
                       : []
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Item {
                    id: briefDelegate
                    required property var modelData
                    readonly property string entryType: modelData && modelData.entryType ? String(modelData.entryType) : "item"
                    readonly property string nid: modelData && modelData.notificationId ? String(modelData.notificationId) : ""
                    readonly property bool isSelected: (entryType === "item" || entryType === "poll") && root.selectedNotificationId === nid
                    readonly property bool isRead: Boolean(modelData && modelData.isRead)
                    readonly property string reqId: (modelData && modelData.invitationRequestId && String(modelData.invitationRequestId).length > 0)
                                                    ? String(modelData.invitationRequestId)
                                                    : ((modelData && modelData.targetRequestId) ? String(modelData.targetRequestId) : "")
                    readonly property string targetSpaceId: (modelData && modelData.invitationSpaceId && String(modelData.invitationSpaceId).length > 0)
                                                            ? String(modelData.invitationSpaceId)
                                                            : ((modelData && modelData.targetSpaceId) ? String(modelData.targetSpaceId) : "")
                    readonly property string spaceName: root.resolvedSpaceName(modelData)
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
                                   : (entryType === "quiet_footer"
                                          ? 32
                                          : (entryType === "poll"
                                                 ? pollRowCard.implicitHeight
                                                 : (entryType === "group" ? groupCardWrapper.implicitHeight : briefCard.implicitHeight))))

                    // 1. Section Header: NEEDS YOU / MOVED / STILL OPEN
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
                            objectName: "activitySectionCount_" + (briefDelegate.modelData && briefDelegate.modelData.bucket ? String(briefDelegate.modelData.bucket) : "")
                            textFormat: Text.PlainText
                            text: briefDelegate.modelData && briefDelegate.modelData.count !== undefined
                                  ? String(briefDelegate.modelData.count) : ""
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }

                        Item { Layout.fillWidth: true }
                    }

                    // 2. Finite Terminator: `✓ That's everything`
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

                    // 3. Quiet Footer Line: `Still open (n) · Earlier ›`
                    RowLayout {
                        visible: briefDelegate.entryType === "quiet_footer"
                        objectName: "activityQuietFooterRow"
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s16
                        anchors.rightMargin: ClarityTokens.space_s16
                        spacing: ClarityTokens.space_s8

                        readonly property int stillOpenCnt: Number(briefDelegate.modelData && briefDelegate.modelData.stillOpenCount || 0)
                        readonly property int earlierCnt: Number(briefDelegate.modelData && briefDelegate.modelData.earlierCount || 0)
                        readonly property bool stillExpanded: Boolean(briefDelegate.modelData && briefDelegate.modelData.stillOpenExpanded)

                        Item { Layout.fillWidth: true }

                        Text {
                            objectName: "activityStillOpenToggle"
                            Accessible.role: Accessible.Button
                            Accessible.name: text
                            visible: parent.stillOpenCnt > 0
                            textFormat: Text.PlainText
                            text: ClarityStrings.format(ClarityStrings.activityStillOpenCount, { count: parent.stillOpenCnt }) +
                                  (parent.stillExpanded ? " ⌄" : "")
                            color: stillHover.hovered ? ClarityTokens.accent : ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.Medium

                            HoverHandler { id: stillHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.feedModel && typeof root.feedModel.toggleStillOpenExpanded === "function") {
                                    root.feedModel.toggleStillOpenExpanded()
                                }
                            }
                        }

                        Text {
                            visible: parent.stillOpenCnt > 0 && parent.earlierCnt > 0
                            textFormat: Text.PlainText
                            text: "·"
                            color: ClarityTokens.textTertiary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }

                        Text {
                            objectName: "activityEarlierToggle"
                            Accessible.role: Accessible.Button
                            Accessible.name: text
                            visible: parent.earlierCnt > 0
                            textFormat: Text.PlainText
                            text: ClarityStrings.activityEarlierDisclosure
                            color: earlierHover.hovered ? ClarityTokens.accent : ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.Medium

                            HoverHandler { id: earlierHover }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.feedModel) root.feedModel.earlierMode = true
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }

                    // 4. Open Poll Row INSIDE `Needs you` (compact subject-first row; live ballot ONLY in detail pane!)
                    Rectangle {
                        id: pollRowCard
                        objectName: "activityPollRow_" + (briefDelegate.modelData && briefDelegate.modelData.postId ? String(briefDelegate.modelData.postId) : "")
                        Accessible.role: Accessible.ListItem
                        Accessible.name: (briefDelegate.modelData && briefDelegate.modelData.title) ? String(briefDelegate.modelData.title) : ""
                        Accessible.selected: briefDelegate.isSelected
                        visible: briefDelegate.entryType === "poll"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: pollRowLayout.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r10
                        color: briefDelegate.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (pollRowHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler { id: pollRowHover }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.appController && briefDelegate.nid.length > 0) {
                                root.appController.selectNotification(briefDelegate.nid)
                            }
                        }

                        RowLayout {
                            id: pollRowLayout
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            Item {
                                Layout.alignment: Qt.AlignTop
                                Layout.preferredWidth: ClarityTokens.avatar_message
                                Layout.preferredHeight: ClarityTokens.avatar_message

                                Rectangle {
                                    anchors.centerIn: parent
                                    width: ClarityTokens.avatar_message
                                    height: ClarityTokens.avatar_message
                                    radius: ClarityTokens.avatar_message / 2
                                    color: ClarityTokens.surfaceSelected

                                    ClarityIcon {
                                        anchors.centerIn: parent
                                        iconUrl: ClarityIcons.spacesPoll
                                        size: 16
                                        color: ClarityTokens.accentText
                                    }
                                }

                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    width: 8
                                    height: 8
                                    radius: 4
                                    color: ClarityTokens.accent
                                    border.width: 1.5
                                    border.color: briefDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                spacing: 2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s4

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        textFormat: Text.PlainText
                                        text: (briefDelegate.modelData && briefDelegate.modelData.title) ? String(briefDelegate.modelData.title) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: Boolean(briefDelegate.modelData && briefDelegate.modelData.timestampText)
                                        textFormat: Text.PlainText
                                        text: (briefDelegate.modelData && briefDelegate.modelData.timestampText) ? String(briefDelegate.modelData.timestampText) : ""
                                        color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                RowLayout {
                                    id: pollMetaRow
                                    Layout.fillWidth: true
                                    spacing: 4

                                    Text {
                                        visible: briefDelegate.spaceName.length > 0
                                        Layout.maximumWidth: Math.max(48, Math.round((root.width - 96) * 0.40))
                                        textFormat: Text.PlainText
                                        text: briefDelegate.spaceName
                                        color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: briefDelegate.spaceName.length > 0
                                        textFormat: Text.PlainText
                                        text: "·"
                                        color: ClarityTokens.textTertiary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        textFormat: Text.PlainText
                                        text: (briefDelegate.modelData && briefDelegate.modelData.question && String(briefDelegate.modelData.question).length > 0)
                                              ? String(briefDelegate.modelData.question)
                                              : ClarityStrings.spacesPollChooseOne
                                        color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    // 5. Subject-First Collapsed / Expanded Grouped Activity Card (`docs/SPACES-UX-CONCEPT.md` §3.4)
                    Item {
                        id: groupCardWrapper
                        visible: briefDelegate.entryType === "group"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: groupCard.implicitHeight

                        readonly property color cardBg:
                            (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                            ? ClarityTokens.surfaceSelected
                            : (groupHover.hovered && !briefDelegate.groupExpanded
                                   ? ClarityTokens.surfaceHover
                                   : ClarityTokens.surfaceCanvas)
                        readonly property var avatars:
                            (briefDelegate.modelData && root.isListLike(briefDelegate.modelData.actorAvatars))
                            ? briefDelegate.modelData.actorAvatars : []
                        readonly property int overflowActors:
                            Number(briefDelegate.modelData && briefDelegate.modelData.overflowActorCount || 0)
                        readonly property var allChildren:
                            (briefDelegate.modelData && root.isListLike(briefDelegate.modelData.children))
                            ? briefDelegate.modelData.children : []
                        readonly property int visibleChildLimit: 5

                        Rectangle {
                            id: groupCard
                            objectName: "activityGroupCard_" + briefDelegate.groupId
                            Accessible.role: Accessible.ListItem
                            Accessible.name: ((briefDelegate.modelData && briefDelegate.modelData.targetTitle) ? String(briefDelegate.modelData.targetTitle) : "") +
                                             (briefDelegate.spaceName.length > 0 ? (", " + briefDelegate.spaceName) : "")
                            Accessible.selected: briefDelegate.groupSelected
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            implicitHeight: groupCol.implicitHeight + ClarityTokens.space_s16
                            radius: ClarityTokens.radius_r10
                            clip: true
                            color: groupCardWrapper.cardBg
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: briefDelegate.groupSelected ? ClarityTokens.accent : ClarityTokens.separator

                            HoverHandler { id: groupHover }

                            Menu {
                                id: groupContextMenu

                                MenuItem {
                                    visible: Number(briefDelegate.modelData && briefDelegate.modelData.unreadCount || 0) > 0
                                    height: visible ? implicitHeight : 0
                                    text: ClarityStrings.feedMarkRead
                                    onTriggered: if (root.appController && typeof root.appController.markNotificationIdsRead === "function" &&
                                                     briefDelegate.modelData && root.isListLike(briefDelegate.modelData.itemIds)) {
                                        const ids = []
                                        for (let i = 0; i < briefDelegate.modelData.itemIds.length; ++i) {
                                            ids.push(String(briefDelegate.modelData.itemIds[i]))
                                        }
                                        root.appController.markNotificationIdsRead(ids)
                                    }
                                }

                                MenuItem {
                                    text: briefDelegate.groupExpanded
                                          ? ClarityStrings.activityGroupCollapse
                                          : ClarityStrings.format(ClarityStrings.activityGroupExpand, {
                                                count: Number(briefDelegate.modelData && briefDelegate.modelData.totalCount || 0)
                                            })
                                    onTriggered: if (root.feedModel && typeof root.feedModel.toggleGroupExpanded === "function") {
                                        root.feedModel.toggleGroupExpanded(briefDelegate.groupId)
                                    }
                                }
                            }

                            ColumnLayout {
                                id: groupCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s8
                                spacing: ClarityTokens.space_s8

                                // Subject-First Group Header (V1 + V2 + Blocker #3):
                                // - Line 1 spans FULL card width so `<Work title> · N new` is NEVER crushed to 70 px!
                                // - `· N new` uses `unreadCount` (hidden when 0) & `accentText` on selection (>=4.5:1 contrast).
                                // - Line 2 shows crisp 18 px non-clipping side-by-side avatars (+N) + `<Space> · <reason>`.
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s4

                                    Item {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        implicitHeight: groupTextCol.implicitHeight

                                        MouseArea {
                                            anchors.fill: parent
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: (mouse) => {
                                                if (mouse.button === Qt.RightButton) {
                                                    groupContextMenu.popup()
                                                    return
                                                }
                                                if (root.appController && briefDelegate.modelData && briefDelegate.modelData.primaryItemId) {
                                                    root.appController.selectNotification(String(briefDelegate.modelData.primaryItemId))
                                                }
                                            }
                                        }

                                        ColumnLayout {
                                            id: groupTextCol
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            spacing: ClarityTokens.space_s4

                                            // Line 1: [dot] <Work title> [· N new when unreadCount > 0] [time]
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 5

                                                Rectangle {
                                                    visible: Number(briefDelegate.modelData && briefDelegate.modelData.unreadCount || 0) > 0
                                                    Layout.alignment: Qt.AlignVCenter
                                                    width: 7
                                                    height: 7
                                                    radius: 3.5
                                                    color: briefDelegate.groupSelected ? ClarityTokens.accentText : ClarityTokens.accent
                                                }

                                                Text {
                                                    objectName: "activityGroupTitle_" + briefDelegate.groupId
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 0
                                                    textFormat: Text.PlainText
                                                    text: (briefDelegate.modelData && briefDelegate.modelData.targetTitle && String(briefDelegate.modelData.targetTitle).length > 0)
                                                          ? String(briefDelegate.modelData.targetTitle)
                                                          : ClarityStrings.spacesComments
                                                    color: ClarityTokens.textPrimary
                                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                                    font.weight: briefDelegate.isRead ? Font.Normal : Font.DemiBold
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    objectName: "activityGroupCount_" + briefDelegate.groupId
                                                    visible: Number(briefDelegate.modelData && briefDelegate.modelData.unreadCount || 0) > 0
                                                    textFormat: Text.PlainText
                                                    text: root.formatNewCountSuffix(briefDelegate.modelData && briefDelegate.modelData.unreadCount)
                                                    color: briefDelegate.groupSelected ? ClarityTokens.accentText : ClarityTokens.accent
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    font.weight: Font.DemiBold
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

                                            // Line 2: Crisp non-clipping 18 px avatar strip (+N) + `<Real Space>` (<=40%) · `<reason>`
                                            RowLayout {
                                                id: groupLine2Row
                                                Layout.fillWidth: true
                                                spacing: 4

                                                Row {
                                                    objectName: "activityGroupAvatarStrip_" + briefDelegate.groupId
                                                    Layout.alignment: Qt.AlignVCenter
                                                    spacing: 2

                                                    Repeater {
                                                        model: groupCardWrapper.avatars.length > 0
                                                               ? groupCardWrapper.avatars.slice(0, 3)
                                                               : [{
                                                                   mxc: (briefDelegate.modelData && briefDelegate.modelData.primaryItem && briefDelegate.modelData.primaryItem.actorAvatarMxc)
                                                                        ? String(briefDelegate.modelData.primaryItem.actorAvatarMxc) : "",
                                                                   monogram: (briefDelegate.modelData && briefDelegate.modelData.primaryItem && briefDelegate.modelData.primaryItem.actorAvatarMonogram)
                                                                             ? String(briefDelegate.modelData.primaryItem.actorAvatarMonogram) : "AL",
                                                                   colorIndex: (briefDelegate.modelData && briefDelegate.modelData.primaryItem && briefDelegate.modelData.primaryItem.actorAvatarColorIndex !== undefined)
                                                                               ? briefDelegate.modelData.primaryItem.actorAvatarColorIndex : 0
                                                               }]

                                                        ClarityAvatar {
                                                            required property var modelData
                                                            size: 18
                                                            mxcUri: modelData.mxc ? String(modelData.mxc) : ""
                                                            monogram: modelData.monogram ? String(modelData.monogram) : "AL"
                                                            colorIndex: modelData.colorIndex !== undefined ? modelData.colorIndex : 0
                                                            ringColor: groupCardWrapper.cardBg
                                                        }
                                                    }

                                                    Rectangle {
                                                        visible: groupCardWrapper.overflowActors > 0
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        height: 18
                                                        width: overflowActorTxt.implicitWidth + 6
                                                        radius: 9
                                                        color: ClarityTokens.surfaceRaised
                                                        border.width: 1
                                                        border.color: ClarityTokens.separator

                                                        Text {
                                                            id: overflowActorTxt
                                                            anchors.centerIn: parent
                                                            textFormat: Text.PlainText
                                                            text: "+" + groupCardWrapper.overflowActors
                                                            color: ClarityTokens.textPrimary
                                                            font.pixelSize: 9
                                                            font.weight: Font.DemiBold
                                                        }
                                                    }
                                                }

                                                Text {
                                                    objectName: "activityGroupSpace_" + briefDelegate.groupId
                                                    visible: briefDelegate.spaceName.length > 0
                                                    Layout.maximumWidth: Math.max(48, Math.round((root.width - 132) * 0.38))
                                                    textFormat: Text.PlainText
                                                    text: briefDelegate.spaceName
                                                    color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                                           ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    font.weight: Font.Medium
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    visible: briefDelegate.spaceName.length > 0
                                                    textFormat: Text.PlainText
                                                    text: "·"
                                                    color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                                           ? ClarityTokens.textPrimary : ClarityTokens.textTertiary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }

                                                Text {
                                                    objectName: "activityGroupReason_" + briefDelegate.groupId
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 0
                                                    textFormat: Text.PlainText
                                                    text: briefDelegate.entryType === "group"
                                                          ? root.formatGroupReason(
                                                                briefDelegate.modelData.reasonKind ? String(briefDelegate.modelData.reasonKind) : "",
                                                                briefDelegate.modelData.reasonActor ? String(briefDelegate.modelData.reasonActor) : "",
                                                                briefDelegate.modelData.reasonExcerpt ? String(briefDelegate.modelData.reasonExcerpt) : "",
                                                                briefDelegate.modelData.totalCount)
                                                          : ""
                                                    color: (briefDelegate.groupSelected && !briefDelegate.groupExpanded)
                                                           ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                    }

                                    // Trailing Chevron to expand/collapse group (NO extra inline buttons!)
                                    ClarityButton {
                                        objectName: "activityGroupToggleBtn_" + briefDelegate.groupId
                                        Layout.alignment: Qt.AlignTop
                                        variant: "icon"
                                        implicitWidth: 22
                                        implicitHeight: 22
                                        iconSource: briefDelegate.groupExpanded
                                                    ? ClarityIcons.actionChevronDown
                                                    : ClarityIcons.actionChevronRight
                                        accessibleLabel: briefDelegate.groupExpanded
                                                         ? ClarityStrings.activityGroupCollapse
                                                         : ClarityStrings.format(ClarityStrings.activityGroupExpand, {
                                                               count: Number(briefDelegate.modelData && briefDelegate.modelData.totalCount || 0)
                                                           })
                                        onClicked: if (root.feedModel && typeof root.feedModel.toggleGroupExpanded === "function") {
                                            root.feedModel.toggleGroupExpanded(briefDelegate.groupId)
                                        }
                                    }
                                }

                                // Expanded compact 1-line child rows (`Author · excerpt · time`, up to 5 + `+N more in Discussion ›`)
                                ColumnLayout {
                                    objectName: "activityGroupChildren_" + briefDelegate.groupId
                                    visible: briefDelegate.groupExpanded
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                        color: ClarityTokens.separator
                                    }

                                    Repeater {
                                        model: (briefDelegate.entryType === "group" && briefDelegate.groupExpanded)
                                               ? groupCardWrapper.allChildren.slice(0, groupCardWrapper.visibleChildLimit) : []

                                        Rectangle {
                                            required property var modelData
                                            readonly property string childId: modelData && modelData.notificationId ? String(modelData.notificationId) : ""
                                            readonly property bool childSelected: root.selectedNotificationId === childId
                                            objectName: "activityGroupChild_" + childId
                                            Accessible.role: Accessible.ListItem
                                            Accessible.name: (modelData && modelData.actorName ? String(modelData.actorName) + ": " : "") +
                                                             (modelData && modelData.body ? String(modelData.body) : "")
                                            Accessible.selected: childSelected
                                            Layout.fillWidth: true
                                            implicitHeight: 28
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

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: ClarityTokens.space_s8
                                                anchors.rightMargin: ClarityTokens.space_s8
                                                spacing: 4

                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: root.firstNameOf(modelData && modelData.actorName ? String(modelData.actorName) : "")
                                                    color: childSelected ? ClarityTokens.accentText : ClarityTokens.textPrimary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    font.weight: Font.DemiBold
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: "·"
                                                    color: ClarityTokens.textTertiary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 0
                                                    textFormat: Text.PlainText
                                                    text: (modelData && modelData.body && String(modelData.body).length > 0)
                                                          ? String(modelData.body)
                                                          : (modelData && modelData.title ? String(modelData.title) : "")
                                                    color: childSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    textFormat: Text.PlainText
                                                    text: modelData && modelData.timestampText ? String(modelData.timestampText) : ""
                                                    color: childSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }
                                            }
                                        }
                                    }

                                    // `+N more in Discussion ›` when > 5 children
                                    Rectangle {
                                        visible: groupCardWrapper.allChildren.length > groupCardWrapper.visibleChildLimit
                                        objectName: "activityGroupMoreInDiscussion_" + briefDelegate.groupId
                                        Accessible.role: Accessible.Button
                                        Accessible.name: ClarityStrings.format(ClarityStrings.activityGroupMoreInDiscussion, {
                                            count: Math.max(0, groupCardWrapper.allChildren.length - groupCardWrapper.visibleChildLimit)
                                        })
                                        Layout.fillWidth: true
                                        implicitHeight: 28
                                        radius: ClarityTokens.radius_r6
                                        color: moreDiscHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                                        HoverHandler { id: moreDiscHover }

                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            anchors.left: parent.left
                                            anchors.leftMargin: ClarityTokens.space_s8
                                            textFormat: Text.PlainText
                                            text: ClarityStrings.format(ClarityStrings.activityGroupMoreInDiscussion, {
                                                count: groupCardWrapper.allChildren.length - groupCardWrapper.visibleChildLimit
                                            })
                                            color: ClarityTokens.accent
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: Font.Medium
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.openGroupInDiscussion(briefDelegate.modelData)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 6. Subject-First Single Activity Briefing Card (only Invitations carry inline Accept/Decline)
                    Rectangle {
                        id: briefCard
                        objectName: "activityBriefingItem_" + briefDelegate.nid
                        Accessible.role: Accessible.ListItem
                        Accessible.name: root.subjectTitleForItem(briefDelegate.modelData) +
                                         (briefDelegate.spaceName.length > 0 ? (", " + briefDelegate.spaceName) : "")
                        Accessible.selected: briefDelegate.isSelected
                        visible: briefDelegate.entryType === "item"
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: briefCol.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r10
                        color: briefDelegate.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (briefHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler { id: briefHover }

                        Menu {
                            id: singleItemContextMenu

                            MenuItem {
                                text: briefDelegate.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead
                                onTriggered: if (root.appController && briefDelegate.nid.length > 0) {
                                    root.appController.toggleNotificationRead(briefDelegate.nid)
                                }
                            }

                            MenuItem {
                                visible: Boolean(briefDelegate.modelData && briefDelegate.modelData.browserUrl && String(briefDelegate.modelData.browserUrl).length > 0)
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.feedOpenInBrowserAction
                                onTriggered: if (root.appController && briefDelegate.nid.length > 0) {
                                    root.appController.selectNotification(briefDelegate.nid)
                                    root.appController.openSelectedNotification(true)
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                            cursorShape: Qt.PointingHandCursor
                            onClicked: (mouse) => {
                                if (mouse.button === Qt.RightButton) {
                                    singleItemContextMenu.popup()
                                    return
                                }
                                if (root.appController && briefDelegate.nid.length > 0) {
                                    root.appController.selectNotification(briefDelegate.nid)
                                }
                            }
                            onDoubleClicked: (mouse) => {
                                if (mouse.button !== Qt.LeftButton || !root.appController || briefDelegate.nid.length === 0) return
                                root.appController.selectNotification(briefDelegate.nid)
                                const m = briefDelegate.modelData
                                if (m.targetRoomId && String(m.targetRoomId).length > 0 &&
                                    m.targetMessageId && String(m.targetMessageId).length > 0 &&
                                    typeof root.appController.openCommentDeepLink === "function") {
                                    root.appController.openCommentDeepLink(
                                        String(m.targetRoomId), String(m.targetMessageId),
                                        m.targetSpaceId ? String(m.targetSpaceId) : "",
                                        m.targetPostId ? String(m.targetPostId) : "",
                                        root.subjectTitleForItem(m))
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
                                        border.width: 1.5
                                        border.color: briefDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    spacing: 2

                                    // Line 1: `<Work title>` + timestamp + subtle target icon
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: ClarityTokens.space_s4

                                        Text {
                                            objectName: "activityItemTitle_" + briefDelegate.nid
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            textFormat: Text.PlainText
                                            text: root.subjectTitleForItem(briefDelegate.modelData)
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                                            font.weight: briefDelegate.isRead ? Font.Normal : Font.DemiBold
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
                                            size: 12
                                            color: briefDelegate.isSelected
                                                   ? ClarityTokens.accentText
                                                   : ClarityTokens.textSecondary
                                        }
                                    }

                                    // Line 2: `<Real Space name>` (≤40% width) · `<reason>`
                                    RowLayout {
                                        id: singleLine2Row
                                        Layout.fillWidth: true
                                        spacing: 4

                                        Text {
                                            objectName: "activityItemSpace_" + briefDelegate.nid
                                            visible: briefDelegate.spaceName.length > 0 && !briefDelegate.isSpaceInvitation
                                            Layout.maximumWidth: Math.max(48, Math.round((root.width - 96) * 0.40))
                                            textFormat: Text.PlainText
                                            text: briefDelegate.spaceName
                                            color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            font.weight: Font.Medium
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            visible: briefDelegate.spaceName.length > 0 && !briefDelegate.isSpaceInvitation
                                            textFormat: Text.PlainText
                                            text: "·"
                                            color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textTertiary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            textFormat: Text.PlainText
                                            text: root.formatSingleReason(briefDelegate.modelData)
                                            color: briefDelegate.isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }

                            // Inline Accept / Decline ONLY on actionable Space invitation cards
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

            // Legacy flat ListView fallback (only for QML unit tests that pass a minimal mock model without `briefingEntries`)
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
                        notificationId, hasDocumentTarget, documentKind, browserUrl, "")

                    width: ListView.view.width
                    implicitHeight: rowCard.implicitHeight
                    height: implicitHeight

                    Rectangle {
                        id: rowCard
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: rowLayout.implicitHeight + ClarityTokens.space_s20
                        height: implicitHeight
                        radius: ClarityTokens.radius_r10
                        color: notifDelegate.isSelected
                               ? ClarityTokens.surfaceSelected
                               : (rowHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler { id: rowHover }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.appController) root.appController.selectNotification(notifDelegate.notificationId)
                        }

                        RowLayout {
                            id: rowLayout
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: ClarityTokens.space_s12
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            ClarityAvatar {
                                mxcUri: notifDelegate.actorAvatarMxc
                                monogram: notifDelegate.actorAvatarMonogram.length > 0 ? notifDelegate.actorAvatarMonogram : "AL"
                                colorIndex: notifDelegate.actorAvatarColorIndex
                                size: ClarityTokens.avatar_message
                                ringColor: notifDelegate.isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceSidebar
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s2

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: notifDelegate.title
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    font.weight: notifDelegate.isRead ? Font.Normal : Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                Text {
                                    visible: notifDelegate.body.length > 0
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: notifDelegate.body
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }

            // Sidebar empty state
            ColumnLayout {
                visible: root.feedModel && root.feedModel.count === 0 &&
                         (!root.hasBriefingModel || briefingListView.count === 0) &&
                         !root.feedModel.loading && !root.feedModel.loadFailed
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
                    textFormat: Text.PlainText
                    text: ClarityStrings.feedEmptyTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    wrapMode: Text.Wrap
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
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
                    textFormat: Text.PlainText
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
