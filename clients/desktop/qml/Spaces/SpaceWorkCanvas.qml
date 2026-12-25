import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity
import Alkemio.App

// Spaces Column 3 Active Work Canvas (`docs/SPACES-UX-CONCEPT.md` §2 & §3.2):
// - Cold launch with no active Space: ONE quiet empty state (no duplicated Continue Working list).
// - Updates scope: live on-demand Space Updates timeline + composer.
// - Review Mode: collapsed 1-line parent callout strip (`Responding to: <title> ⌄`, expands inline
//   up to 40% height, remembered per callout) + Response Reader (`J` next / `K` prev tooltips).
// - Poll card: strictly gated by Rust `shouldShowPollResults` / `shouldShowPollTotal`.
// - Memo attachment card: `Open beside` (default, `Ctrl+\`) / `Showing beside ✓` + `Open in window`
//   (no duplicate top-bar "Dock memo" button).
// - 4-Tier Docked Memo Layout (`resolveDockedMemoLayout`): full side-by-side (`>=1340`) OR
//   1-line collapsible `From: <title> ⌄` reference strip + clean 1-row docked Memo header (`<1340`).
//   Docking or resizing NEVER closes Discussion!
Rectangle {
    id: root
    objectName: "spaceWorkCanvas"

    property var appController: null
    property string dockedMemoLayoutMode: "full_workbench"
    property bool dockedSidebarVisible: true

    signal toggleDockedSidebarRequested()

    readonly property string activeLensId: (appController && appController.activeSpaceLensId) ? appController.activeSpaceLensId : ""
    readonly property bool isForumActive: Boolean(appController && appController.forumActive)
    readonly property bool hasActiveLens: activeLensId.length > 0
    readonly property bool hasActiveWorkSurface: hasActiveLens || isForumActive
    readonly property string currentScope: (appController && appController.spaceScope) ? appController.spaceScope : "all"
    readonly property var postCan: (post && post.can) ? post.can : ({})
    readonly property bool canEditPost: Boolean(postCan && (postCan.update || postCan.edit))
    readonly property bool canDeletePost: Boolean(postCan && postCan.delete)
    readonly property bool canPublishPost: Boolean(postCan && postCan.publish)
    readonly property bool canReactPost: Boolean(postCan && postCan.react)
    readonly property bool canRespondToPost: Boolean(postCan && postCan.respond)
    readonly property var availablePostEvents: (post && post.available_events) ? post.available_events : []
    readonly property bool hasPublishEvent: availablePostEvents.indexOf("PUBLISH") >= 0
    readonly property bool hasArchiveEvent: availablePostEvents.indexOf("ARCHIVE") >= 0
    readonly property int postReactionTotal: (post && post.reaction_total !== undefined) ? Number(post.reaction_total) : 0
    readonly property string myReactionEmoji: (post && post.my_reaction_emoji) ? String(post.my_reaction_emoji) : ""
    readonly property var postReactionEmojis: (post && post.reaction_emojis) ? post.reaction_emojis : []
    readonly property var allowedReactionEmojis: (post && post.allowed_reaction_emojis && post.allowed_reaction_emojis.length > 0)
                                                 ? post.allowed_reaction_emojis
                                                 : ["👍", "❤️", "🎉", "💡", "👀"]
    readonly property var spaceDetailMap: (appController && appController.activeSpaceDetail) ? appController.activeSpaceDetail : ({})
    readonly property string spaceMembershipStatus: (spaceDetailMap && spaceDetailMap.membership && spaceDetailMap.membership.status)
                                                    ? String(spaceDetailMap.membership.status) : ""
    readonly property bool canApplyToActiveSpace: Boolean(hasActiveLens && !isForumActive && spaceDetailMap && spaceDetailMap.can &&
                                                          spaceDetailMap.can.apply && spaceMembershipStatus !== "member" &&
                                                          spaceMembershipStatus !== "applied" && spaceMembershipStatus !== "invited")
    readonly property bool activeSpaceApplicationPending: Boolean(hasActiveLens && !isForumActive && spaceMembershipStatus === "applied")
    property bool reactionPickerOpen: false
    property bool deleteConfirmOpen: false
    readonly property bool inReviewMode: Boolean(appController && appController.spaceReviewMode)
    readonly property var parentCallout: (appController && appController.activePostDetail) ? appController.activePostDetail : ({})
    readonly property string parentCalloutId: (parentCallout && parentCallout.id) ? String(parentCallout.id) : ""
    readonly property string parentCalloutTitle: (parentCallout && parentCallout.title) ? String(parentCallout.title) : ""
    readonly property var post: inReviewMode
        ? ((appController && appController.activeResponseDetail) ? appController.activeResponseDetail : ({}))
        : parentCallout
    readonly property string postId: post && post.id ? String(post.id) : ""
    readonly property string contentKind: post && post.content_kind ? String(post.content_kind) : ""
    readonly property var poll: (post && post.poll) ? post.poll : null
    readonly property var doc: (post && post.document) ? post.document : null
    readonly property var eventInfo: (post && post.event) ? post.event : null
    readonly property var linkInfo: (post && post.link) ? post.link : null
    readonly property var galleryItems: (post && post.gallery) ? post.gallery : []
    readonly property var curatedContributors: (post && post.curated_contributors) ? post.curated_contributors : []
    readonly property var curatedSpaces: (post && post.curated_spaces) ? post.curated_spaces : []
    readonly property var roomRef: (post && post.room) ? post.room : null
    readonly property string commentsRoomId: (roomRef && roomRef.id) ? String(roomRef.id) : ""
    readonly property int commentsCount: (roomRef && roomRef.message_count !== undefined) ? Number(roomRef.message_count) : 0
    readonly property int responseCount: (post && post.response_count !== undefined) ? Number(post.response_count) : 0
    readonly property bool hasCommentsRoom: commentsRoomId.length > 0
    readonly property bool isMemoDoc: Boolean(doc && (!doc.doc_type || String(doc.doc_type).toLowerCase() === "memo"))
    readonly property bool hasDockedMemo: Boolean(appController && appController.hasDockedMemo)
    readonly property string dockedMemoId: (appController && appController.dockedMemoId) ? String(appController.dockedMemoId) : ""
    readonly property string dockedMemoTitle: (appController && appController.dockedMemoTitle) ? String(appController.dockedMemoTitle) : ClarityStrings.docKindMemo
    readonly property string dockedMemoDiscRoomId: (appController && appController.dockedMemoDiscussionRoomId)
                                                   ? String(appController.dockedMemoDiscussionRoomId) : ""
    readonly property string dockedMemoOwnerTitle: (appController && appController.dockedMemoOwnerTitle && String(appController.dockedMemoOwnerTitle).length > 0)
                                                   ? String(appController.dockedMemoOwnerTitle) : dockedMemoTitle
    readonly property int dockedMemoDiscCount: (appController && appController.dockedMemoDiscussionCount !== undefined)
                                               ? Number(appController.dockedMemoDiscussionCount) : 0
    readonly property var dockedMemoCtrl: (appController && appController.dockedMemoController) ? appController.dockedMemoController : null
    readonly property bool isCurrentMemoDocked: Boolean(isMemoDoc && doc && doc.id && dockedMemoId === String(doc.id))
    readonly property bool useCompactReferenceStrip:
        hasDockedMemo &&
        (dockedMemoLayoutMode === "reference_strip_side_discussion" ||
         dockedMemoLayoutMode === "reference_strip_overlay_drawer")

    // Collapsed 1-line parent callout strip in Review Mode (remembered per callout!)
    property bool reviewParentExpanded: false
    // Collapsible 1-line `From: <title> ⌄` strip in `<1340` docked Memo tiers
    property bool dockedReferenceExpanded: false

    onParentCalloutIdChanged: {
        reviewParentExpanded = Boolean(appController && typeof appController.isReviewParentExpanded === "function" &&
                                       parentCalloutId.length > 0 && appController.isReviewParentExpanded(parentCalloutId))
    }
    onInReviewModeChanged: {
        if (inReviewMode) {
            reviewParentExpanded = Boolean(appController && typeof appController.isReviewParentExpanded === "function" &&
                                           parentCalloutId.length > 0 && appController.isReviewParentExpanded(parentCalloutId))
        }
    }
    onHasDockedMemoChanged: {
        if (!hasDockedMemo) dockedReferenceExpanded = false
    }

    // Inline Poll local selection (NEVER auto-votes on click — requires explicit Submit button!)
    property var selectedPollOptionIds: []
    property bool pollSubmitting: false

    onPostIdChanged: syncPollSelectionFromPost()
    onPostChanged: syncPollSelectionFromPost()

    function syncPollSelectionFromPost() {
        pollSubmitting = false
        if (poll && poll.my_votes && poll.my_votes.length > 0) {
            const copy = []
            for (let i = 0; i < poll.my_votes.length; ++i) {
                copy.push(String(poll.my_votes[i]))
            }
            selectedPollOptionIds = copy
        } else {
            selectedPollOptionIds = []
        }
    }

    readonly property var pollEval: {
        if (!poll || poll.status === "closed") {
            return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
        }
        const minC = poll.min_choices !== undefined ? Number(poll.min_choices) : 1
        const maxC = poll.max_choices !== undefined ? Number(poll.max_choices) : 0
        const allowsMultiple = Boolean(poll.allows_multiple)
        if (root.appController && typeof root.appController.evaluatePollSelection === "function") {
            return root.appController.evaluatePollSelection(minC, maxC, allowsMultiple, selectedPollOptionIds.length)
        }
        return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" }
    }

    readonly property bool pollHasVoted: Boolean(poll && poll.my_votes && poll.my_votes.length > 0)
    readonly property string pollResultsVisibility: (poll && poll.results_visibility)
                                                    ? String(poll.results_visibility) : "visible"
    readonly property bool pollHasAnyOptionCounts: {
        if (!poll || !poll.options) return false
        for (let i = 0; i < poll.options.length; ++i) {
            const o = poll.options[i]
            if (o && ((o.votes !== undefined && o.votes !== null) ||
                      (o.percentage !== undefined && o.percentage !== null))) {
                return true
            }
        }
        return false
    }
    readonly property bool pollShowResults:
        Boolean(poll && root.appController && typeof root.appController.shouldShowPollResults === "function"
                ? root.appController.shouldShowPollResults(pollHasVoted, pollResultsVisibility, pollHasAnyOptionCounts)
                : (pollHasAnyOptionCounts && (pollHasVoted || pollResultsVisibility === "visible")))
    readonly property bool pollHasTotal: Boolean(poll && poll.total_votes !== undefined && poll.total_votes !== null)
    readonly property bool pollShowTotal:
        Boolean(poll && root.appController && typeof root.appController.shouldShowPollTotal === "function"
                ? root.appController.shouldShowPollTotal(pollHasVoted, pollResultsVisibility, pollHasTotal)
                : (pollHasTotal && (pollHasVoted || pollResultsVisibility !== "hidden")))

    function togglePollOption(optId) {
        if (!poll || poll.status === "closed") return
        const idStr = String(optId)
        const effMax = pollEval.effectiveMax
        const cur = selectedPollOptionIds.slice()
        const idx = cur.indexOf(idStr)
        if (idx >= 0) {
            cur.splice(idx, 1)
            selectedPollOptionIds = cur
            return
        }
        if (effMax === 1) {
            selectedPollOptionIds = [idStr]
            return
        }
        if (effMax > 0 && cur.length >= effMax) {
            return
        }
        cur.push(idStr)
        selectedPollOptionIds = cur
    }

    readonly property bool pollCanSubmit:
        Boolean(poll && poll.status !== "closed" && !pollSubmitting && pollEval.canSubmit)

    readonly property string pollChoicesHint: {
        if (!poll || poll.status === "closed") return ""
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

    // Calm ADR-0014 docked Memo save status
    readonly property string dockedMemoStatusLabel: {
        if (!dockedMemoCtrl) return ""
        if (dockedMemoCtrl.viewOnly) return ClarityStrings.docStatusViewOnly
        if (dockedMemoCtrl.phase === "connecting") return ClarityStrings.docStatusConnecting
        if (dockedMemoCtrl.phase === "loading") return ClarityStrings.docStatusLoading
        if (dockedMemoCtrl.phase === "reconnecting") return ClarityStrings.docStatusReconnecting
        if (dockedMemoCtrl.phase === "offline") return ClarityStrings.docStatusOffline
        if (dockedMemoCtrl.saveState === "delayed") return ClarityStrings.docStatusSaveDelayed
        return ClarityStrings.docStatusSaved
    }
    readonly property string dockedMemoStatusIcon: {
        if (!dockedMemoCtrl) return ClarityIcons.docSaved
        if (dockedMemoCtrl.viewOnly) return ClarityIcons.docViewOnly
        if (dockedMemoCtrl.phase === "offline") return ClarityIcons.docOffline
        if (dockedMemoCtrl.saveState === "delayed") return ClarityIcons.docSaveDelayed
        return ClarityIcons.docSaved
    }

    function docIconForType(docType) {
        if (docType === "whiteboard") return ClarityIcons.docWhiteboard
        if (docType === "office_text") return ClarityIcons.docOfficeText
        if (docType === "office_sheet") return ClarityIcons.docOfficeSheet
        if (docType === "office_slides") return ClarityIcons.docOfficeSlides
        if (docType === "office_drawing") return ClarityIcons.docOfficeDrawing
        if (docType === "pdf") return ClarityIcons.composerFile
        return ClarityIcons.docMemo
    }

    function docActionLabelForType(docType) {
        if (docType === "whiteboard") return ClarityStrings.feedOpenWhiteboard
        if (docType === "memo") return ClarityStrings.feedOpenMemo
        if (docType === "pdf") return ClarityStrings.pdfOpenDocument
        return ClarityStrings.officeOpenDocument
    }

    function docKindLabelForType(docType) {
        if (docType === "whiteboard") return ClarityStrings.feedKindWhiteboard
        if (docType === "memo") return ClarityStrings.feedKindMemo
        if (docType === "office_text") return ClarityStrings.officeTypeText
        if (docType === "office_sheet") return ClarityStrings.officeTypeSheet
        if (docType === "office_slides") return ClarityStrings.officeTypeSlides
        if (docType === "office_drawing") return ClarityStrings.officeTypeDrawing
        if (docType === "pdf") return ClarityStrings.pdfKindLabel
        return ClarityStrings.officeTypeText
    }

    Connections {
        target: root.appController
        ignoreUnknownSignals: true
        function onPollVoteFinished(pid, ok) {
            if (pid === root.postId) {
                root.pollSubmitting = false
            }
        }
        function onSpaceUpdatesSendFinished(ok) {
            if (!updatesComposerRow.pendingSend) return
            const expected = updatesComposerRow.submittedText
            updatesComposerRow.pendingSend = false
            updatesComposerRow.submittedText = ""
            if (ok && updatesInput.text === expected) {
                updatesInput.text = ""
            }
        }
    }

    color: ClarityTokens.surfaceCanvas

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Return Strip banner (`Return to <title>`) when jumped from Activity or Chats
        Rectangle {
            visible: Boolean(root.appController && root.appController.hasReturnTarget)
            objectName: "spacesReturnStrip"
            Layout.fillWidth: true
            Layout.preferredHeight: 38
            color: ClarityTokens.surfaceSelected

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.actionChevronLeft
                    size: 14
                    color: ClarityTokens.accent
                }

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.format(ClarityStrings.spacesReturnTo, {
                        title: (root.appController && root.appController.returnTarget && root.appController.returnTarget.title)
                               ? String(root.appController.returnTarget.title) : ""
                    })
                    color: ClarityTokens.accent
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }

                ClarityButton {
                    variant: "secondary"
                    implicitHeight: 26
                    text: ClarityStrings.spacesClearLens
                    onClicked: if (root.appController) root.appController.returnToPreviousContext()
                }

                ClarityButton {
                    variant: "icon"
                    implicitWidth: 26
                    implicitHeight: 26
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.clearReturnTarget()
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

        // ---- STATE 1: COLD LAUNCH WITH NO ACTIVE SPACE (ONE quiet empty state — zero duplicated Switcher!) ----
        Item {
            visible: !root.hasActiveWorkSurface
            objectName: "spacesSwitcherCanvas"
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(380, parent.width - ClarityTokens.space_s32 * 2)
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
                        iconUrl: ClarityIcons.navSpaces
                        size: 24
                        color: ClarityTokens.textTertiary
                    }
                }

                Text {
                    objectName: "spacesEmptyStateTitle"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                }

                Text {
                    objectName: "spacesEmptyStateBody"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesAllMySpaces
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    wrapMode: Text.Wrap
                    lineHeight: 1.4
                }
            }
        }

        // ---- STATE 2: SPACE UPDATES LIVE TIMELINE (on-demand RoomInterest + Watch toggle) ----
        ColumnLayout {
            visible: root.hasActiveLens && !root.isForumActive && root.currentScope === "updates"
            objectName: "spacesUpdatesCanvas"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Updates header with Watch / Watching toggle (`WP-M7-2`)
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: ClarityTokens.layout_headerHeight

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s16
                    anchors.rightMargin: ClarityTokens.space_s16
                    spacing: ClarityTokens.space_s8

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesScopeUpdates
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                    }

                    ClarityButton {
                        objectName: "spaceUpdatesWatchBtn"
                        visible: Boolean(root.appController && root.appController.spaceUpdatesRoomId && String(root.appController.spaceUpdatesRoomId).length > 0)
                        variant: "secondary"
                        active: Boolean(root.appController && root.appController.spaceUpdatesRoomWatched)
                        implicitHeight: 30
                        iconSource: ClarityIcons.navActivity
                        text: (root.appController && root.appController.spaceUpdatesRoomWatched)
                              ? ClarityStrings.spacesRoomWatching
                              : ClarityStrings.spacesRoomWatch
                        onClicked: if (root.appController) {
                            root.appController.toggleRoomWatched(
                                root.appController.spaceUpdatesRoomId,
                                root.activeLensId,
                                "updates",
                                ClarityStrings.spacesScopeUpdates)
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

            ListView {
                id: updatesListView
                objectName: "spaceUpdatesListView"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                topMargin: ClarityTokens.space_s16
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s12
                model: root.appController ? root.appController.spaceUpdatesTimeline : null
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Item {
                    required property string senderName
                    required property string senderAvatarMxc
                    required property string senderAvatarMonogram
                    required property int senderAvatarColorIndex
                    required property string timeText
                    required property string bodyPlain
                    required property string displayBodyPlain

                    width: ListView.view.width
                    height: updCard.implicitHeight

                    Rectangle {
                        id: updCard
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: Math.min(680, parent.width - ClarityTokens.space_s32)
                        implicitHeight: updCol.implicitHeight + ClarityTokens.space_s24
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.separator

                        RowLayout {
                            id: updCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            ClarityAvatar {
                                Layout.alignment: Qt.AlignTop
                                size: 32
                                mxcUri: senderAvatarMxc
                                monogram: senderAvatarMonogram
                                colorIndex: senderAvatarColorIndex
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: senderName
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: timeText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                ClarityLinkText {
                                    Layout.fillWidth: true
                                    plainText: displayBodyPlain.length > 0 ? displayBodyPlain : bodyPlain
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_body
                                    lineHeight: 1.4
                                    onLinkClicked: (url) => {
                                        if (root.appController && typeof root.appController.openLink === "function") {
                                            root.appController.openLink(url)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    visible: parent.count === 0
                    anchors.centerIn: parent
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesUpdatesEmpty
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                }
            }

            // Updates Composer
            Rectangle {
                visible: Boolean(root.appController && root.appController.spaceUpdatesRoomId && String(root.appController.spaceUpdatesRoomId).length > 0)
                Layout.fillWidth: true
                Layout.preferredHeight: 60
                color: ClarityTokens.surfaceCanvas

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                RowLayout {
                    id: updatesComposerRow
                    property bool pendingSend: false
                    property string submittedText: ""
                    anchors.fill: parent
                    anchors.margins: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s8

                    function submitUpdate() {
                        const trimmed = updatesInput.text.trim()
                        if (trimmed.length === 0 || !root.appController || pendingSend) return
                        submittedText = updatesInput.text
                        pendingSend = true
                        root.appController.sendSpaceUpdatesMessage(trimmed)
                    }

                    TextField {
                        id: updatesInput
                        objectName: "spaceUpdatesInput"
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        placeholderText: ClarityStrings.spacesWriteCommentPlaceholder
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        leftPadding: ClarityTokens.space_s12
                        rightPadding: ClarityTokens.space_s12
                        onAccepted: updatesComposerRow.submitUpdate()

                        background: Rectangle {
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: updatesInput.activeFocus ? 1.5 : 0
                            border.color: ClarityTokens.accent
                        }
                    }

                    ClarityButton {
                        objectName: "spaceUpdatesSendBtn"
                        variant: "primary"
                        implicitWidth: 36
                        implicitHeight: 36
                        cornerRadius: 18
                        enabled: !updatesComposerRow.pendingSend && updatesInput.text.trim().length > 0
                        iconSource: ClarityIcons.composerSend
                        accessibleLabel: ClarityStrings.a11ySendMessage
                        onClicked: updatesComposerRow.submitUpdate()
                    }
                }
            }
        }

        // ---- STATE 3: POST / RESPONSE READER + 4-TIER DOCKED MEMO WORKBENCH ----
        ColumnLayout {
            visible: root.hasActiveWorkSurface && (root.isForumActive || root.currentScope !== "updates")
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Apply-to-join / Application pending bar for non-member Spaces (`WP-M7-2`)
            Rectangle {
                visible: root.canApplyToActiveSpace || root.activeSpaceApplicationPending
                objectName: "spaceApplyBanner"
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                color: ClarityTokens.surfaceRaised

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s16
                    anchors.rightMargin: ClarityTokens.space_s16
                    spacing: ClarityTokens.space_s8

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.activeSpaceApplicationPending
                              ? ClarityStrings.spacesApplyPending
                              : ((root.spaceDetailMap && root.spaceDetailMap.summary && root.spaceDetailMap.summary.display_name)
                                 ? String(root.spaceDetailMap.summary.display_name) : "")
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    ClarityButton {
                        objectName: "spaceCanvasApplyBtn"
                        visible: root.canApplyToActiveSpace
                        variant: "primary"
                        implicitHeight: 30
                        iconSource: ClarityIcons.peopleUserPlus
                        text: ClarityStrings.spacesApplyToJoin
                        onClicked: if (root.appController) root.appController.openSpaceApplyDialog(root.activeLensId)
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

            // Top Reader Bar (hidden in `<1340` compact docked Memo mode where 1-line `From:` strip + 1-row Memo header take over)
            Item {
                visible: !root.useCompactReferenceStrip
                Layout.fillWidth: true
                Layout.preferredHeight: ClarityTokens.layout_headerHeight

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s16
                    anchors.rightMargin: ClarityTokens.space_s16
                    spacing: ClarityTokens.space_s8

                    // Sidebar toggle when auto-hidden in `auto_hide_sidebar` (`1340–1639`) docked Memo tier
                    ClarityButton {
                        objectName: "spaceDockedSidebarToggleBtn"
                        visible: root.hasDockedMemo && root.dockedMemoLayoutMode === "auto_hide_sidebar"
                        variant: "icon"
                        active: root.dockedSidebarVisible
                        implicitWidth: 30
                        implicitHeight: 30
                        iconSource: ClarityIcons.spacesOutline
                        accessibleLabel: ClarityStrings.spacesTitle
                        onClicked: root.toggleDockedSidebarRequested()
                    }

                    // Review Mode Previous (`K`) / Next (`J`) stepper
                    ClarityButton {
                        visible: root.inReviewMode
                        objectName: "spaceReviewPrevBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        iconSource: ClarityIcons.actionChevronLeft
                        enabled: Boolean(root.appController && root.appController.activeResponseIndex > 0)
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.mediaPrevious + " (K)"
                        onClicked: if (root.appController) root.appController.stepSpaceResponse(-1)
                    }
                    ClarityButton {
                        visible: root.inReviewMode
                        objectName: "spaceReviewNextBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        iconSource: ClarityIcons.actionChevronRight
                        enabled: Boolean(root.appController && root.appController.activePostResponses &&
                                         root.appController.activeResponseIndex >= 0 &&
                                         root.appController.activeResponseIndex + 1 < root.appController.activePostResponses.length)
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.mediaNext + " (J)"
                        onClicked: if (root.appController) root.appController.stepSpaceResponse(1)
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: (root.post && root.post.stage_name) ? String(root.post.stage_name) : ""
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                    }

                    // Transient live-update badge (`Updated just now`)
                    Rectangle {
                        objectName: "spaceLiveUpdatedPill"
                        visible: Boolean(root.appController && root.appController.spaceLiveUpdatedVisible)
                        radius: ClarityTokens.radius_capsule
                        color: ClarityTokens.surfaceSelected
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.accent
                        implicitHeight: 24
                        implicitWidth: liveUpdLbl.implicitWidth + ClarityTokens.space_s16

                        Text {
                            id: liveUpdLbl
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: ClarityStrings.spacesLiveUpdated
                            color: ClarityTokens.accentText
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                        }
                    }

                    // Quote in discussion (Note: duplicate top-bar "Dock memo" button removed per WP-M7-1e!)
                    ClarityButton {
                        objectName: "spaceQuoteInDiscussionBtn"
                        visible: root.postId.length > 0 && root.hasCommentsRoom
                        variant: "secondary"
                        implicitHeight: 32
                        iconSource: ClarityIcons.spacesQuote
                        text: ClarityStrings.spacesQuoteInDiscussion
                        onClicked: if (root.appController) {
                            const excerpt = (root.post.tagline && String(root.post.tagline).length > 0)
                                            ? String(root.post.tagline)
                                            : (root.post.title ? String(root.post.title) : "")
                            root.appController.quoteInSpaceDiscussion(excerpt, root.commentsRoomId,
                                root.post.title ? String(root.post.title) : ClarityStrings.spacesComments)
                        }
                    }

                    // Attached Comments drawer toggle
                    ClarityButton {
                        objectName: "spaceToggleCommentsBtn"
                        visible: root.postId.length > 0 && root.hasCommentsRoom
                        variant: "secondary"
                        implicitHeight: 32
                        active: Boolean(root.appController && root.appController.spaceDiscussionVisible)
                        iconSource: ClarityIcons.spacesDiscussion
                        text: root.commentsCount > 0
                              ? (ClarityStrings.spacesComments + " (" + root.commentsCount + ")")
                              : ClarityStrings.spacesComments
                        onClicked: if (root.appController) {
                            if (root.appController.spaceDiscussionVisible) {
                                root.appController.closeSpaceDiscussion()
                            } else {
                                root.appController.openSpaceDiscussion(
                                    root.commentsRoomId,
                                    root.post.title ? String(root.post.title) : ClarityStrings.spacesComments,
                                    "comments")
                            }
                        }
                    }

                    // Post Edit / Publish / Archive / Delete menu (`WP-M7-2`)
                    ClarityButton {
                        id: postMoreBtn
                        objectName: "spacePostMoreBtn"
                        visible: root.postId.length > 0 &&
                                 (root.canEditPost || root.canDeletePost ||
                                  (root.canPublishPost && (root.hasPublishEvent || root.hasArchiveEvent)))
                        variant: "icon"
                        implicitWidth: 32
                        implicitHeight: 32
                        iconSource: ClarityIcons.actionMore
                        accessibleLabel: ClarityStrings.timelineMoreActions
                        onClicked: postMoreMenu.open()

                        Menu {
                            id: postMoreMenu
                            objectName: "spacePostMoreMenu"
                            y: postMoreBtn.height + 4

                            MenuItem {
                                objectName: "spacePostEditMenuItem"
                                visible: root.canEditPost
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.spacesPostEdit
                                onTriggered: if (root.appController) root.appController.openEditPostComposer(root.postId)
                            }

                            MenuItem {
                                objectName: "spacePostPublishMenuItem"
                                visible: root.canPublishPost && root.hasPublishEvent
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.spacesPostPublish
                                onTriggered: if (root.appController) root.appController.setPostStatus(root.postId, "PUBLISH", 1)
                            }

                            MenuItem {
                                objectName: "spacePostArchiveMenuItem"
                                visible: root.canPublishPost && root.hasArchiveEvent
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.spacesPostArchive
                                onTriggered: if (root.appController) root.appController.setPostStatus(root.postId, "ARCHIVE", -1)
                            }

                            MenuItem {
                                objectName: "spacePostDeleteMenuItem"
                                visible: root.canDeletePost
                                height: visible ? implicitHeight : 0
                                text: ClarityStrings.spacesPostDelete
                                onTriggered: root.deleteConfirmOpen = true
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

            // Collapsed 1-line Parent Callout Reference Strip in Review Mode (`Responding to: <title> ⌄`)
            // Expands inline up to 40% height and remembers state per callout!
            Rectangle {
                id: reviewParentStrip
                objectName: "spaceReviewParentStrip"
                visible: root.inReviewMode && root.parentCalloutTitle.length > 0 && !root.useCompactReferenceStrip
                Layout.fillWidth: true
                Layout.preferredHeight: root.reviewParentExpanded
                    ? Math.min(Math.round(root.height * 0.40), reviewParentStripHeader.height + reviewParentExpandedBody.implicitHeight + ClarityTokens.space_s16)
                    : 36
                color: ClarityTokens.surfaceRaised
                clip: true

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Item {
                        id: reviewParentStripHeader
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            Text {
                                objectName: "spaceReviewParentStripLabel"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: ClarityStrings.format(ClarityStrings.spacesRespondingTo, {
                                    title: root.parentCalloutTitle
                                })
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            ClarityIcon {
                                iconUrl: root.reviewParentExpanded ? ClarityIcons.actionChevronUp : ClarityIcons.actionChevronDown
                                size: 13
                                color: ClarityTokens.textSecondary
                            }
                        }

                        MouseArea {
                            objectName: "spaceReviewParentStripToggle"
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.reviewParentExpanded = !root.reviewParentExpanded
                                if (root.appController && typeof root.appController.setReviewParentExpanded === "function") {
                                    root.appController.setReviewParentExpanded(root.parentCalloutId, root.reviewParentExpanded)
                                }
                            }
                        }
                    }

                    Flickable {
                        visible: root.reviewParentExpanded
                        objectName: "spaceReviewParentExpandedBody"
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        contentWidth: width
                        contentHeight: reviewParentExpandedBody.implicitHeight + ClarityTokens.space_s12
                        boundsBehavior: Flickable.StopAtBounds

                        ColumnLayout {
                            id: reviewParentExpandedBody
                            x: ClarityTokens.space_s16
                            width: Math.max(0, parent.width - ClarityTokens.space_s32)
                            spacing: ClarityTokens.space_s4

                            Text {
                                visible: Boolean(root.parentCallout && root.parentCallout.tagline)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (root.parentCallout && root.parentCallout.tagline) ? String(root.parentCallout.tagline) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.Medium
                                wrapMode: Text.Wrap
                            }

                            Text {
                                visible: Boolean(root.parentCallout && root.parentCallout.description)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (root.parentCallout && root.parentCallout.description) ? String(root.parentCallout.description) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                                lineHeight: 1.4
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

            // 1-line Collapsible `From: <title> ⌄` Reference Strip for `<1340` Docked Memo tiers!
            Rectangle {
                id: dockedReferenceStrip
                objectName: "spaceDockedReferenceStrip"
                visible: root.useCompactReferenceStrip && root.postId.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: root.dockedReferenceExpanded
                    ? Math.min(Math.round(root.height * 0.40), 36 + dockedRefBodyCol.implicitHeight + ClarityTokens.space_s16)
                    : 36
                color: ClarityTokens.surfaceRaised
                clip: true

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s12
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            ClarityButton {
                                objectName: "spaceCompactSidebarToggleBtn"
                                variant: "icon"
                                active: root.dockedSidebarVisible
                                implicitWidth: 26
                                implicitHeight: 26
                                iconSource: ClarityIcons.spacesOutline
                                accessibleLabel: ClarityStrings.spacesTitle
                                onClicked: root.toggleDockedSidebarRequested()
                            }

                            Text {
                                objectName: "spaceDockedReferenceStripLabel"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: ClarityStrings.format(ClarityStrings.spacesMemoFromReference, {
                                    title: (root.post && root.post.title) ? String(root.post.title) : ""
                                })
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.Medium
                                elide: Text.ElideRight

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.dockedReferenceExpanded = !root.dockedReferenceExpanded
                                }
                            }

                            ClarityIcon {
                                iconUrl: root.dockedReferenceExpanded ? ClarityIcons.actionChevronUp : ClarityIcons.actionChevronDown
                                size: 13
                                color: ClarityTokens.textSecondary

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.dockedReferenceExpanded = !root.dockedReferenceExpanded
                                }
                            }
                        }
                    }

                    Flickable {
                        visible: root.dockedReferenceExpanded
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        contentWidth: width
                        contentHeight: dockedRefBodyCol.implicitHeight + ClarityTokens.space_s12
                        boundsBehavior: Flickable.StopAtBounds

                        ColumnLayout {
                            id: dockedRefBodyCol
                            x: ClarityTokens.space_s16
                            width: Math.max(0, parent.width - ClarityTokens.space_s32)
                            spacing: ClarityTokens.space_s4

                            Text {
                                visible: Boolean(root.post && root.post.tagline)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (root.post && root.post.tagline) ? String(root.post.tagline) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.Medium
                                wrapMode: Text.Wrap
                            }

                            Text {
                                visible: Boolean(root.post && root.post.description)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (root.post && root.post.description) ? String(root.post.description) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                                lineHeight: 1.4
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

            // Body Split: Full Reference Reader (hidden in `<1340` docked Memo tiers) | Docked Native Memo Pane
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                Flickable {
                    visible: !root.useCompactReferenceStrip
                    objectName: "spaceFullReferencePane"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: root.hasDockedMemo ? 280 : 0
                    Layout.preferredWidth: root.hasDockedMemo ? Math.round(root.width * 0.40) : root.width
                    clip: true
                    contentWidth: width
                    contentHeight: readerCol.implicitHeight + ClarityTokens.space_s32 * 2
                    boundsBehavior: Flickable.StopAtBounds

                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                    Text {
                        visible: root.postId.length === 0
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesEmptyList
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                    }

                    ColumnLayout {
                        id: readerCol
                        visible: root.postId.length > 0
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: ClarityTokens.space_s24
                        width: Math.min(720, Math.max(260, parent.width - ClarityTokens.space_s32 * 2))
                        spacing: ClarityTokens.space_s16

                        // Author row
                        RowLayout {
                            visible: Boolean(root.post && root.post.author)
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ClarityAvatar {
                                size: 28
                                mxcUri: (root.post && root.post.author && root.post.author.avatar_mxc)
                                        ? String(root.post.author.avatar_mxc) : ""
                                monogram: (root.post && root.post.author && root.post.author.avatar_monogram)
                                          ? String(root.post.author.avatar_monogram) : "?"
                                colorIndex: (root.post && root.post.author && root.post.author.avatar_color_index !== undefined)
                                            ? root.post.author.avatar_color_index : 1
                            }

                            Text {
                                objectName: "spacePostAuthorName"
                                textFormat: Text.PlainText
                                text: (root.post && root.post.author && root.post.author.display_name)
                                      ? String(root.post.author.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                            }

                            Item { Layout.fillWidth: true }
                        }

                        // Title + Tagline + Description
                        Text {
                            objectName: "spacePostTitleText"
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: (root.post && root.post.title) ? String(root.post.title) : ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: 22
                            font.weight: Font.Bold
                            wrapMode: Text.Wrap
                        }

                        ClarityLinkText {
                            visible: Boolean(root.post && root.post.tagline && String(root.post.tagline).length > 0)
                            Layout.fillWidth: true
                            plainText: (root.post && root.post.tagline) ? String(root.post.tagline) : ""
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_body
                            lineHeight: 1.4
                            onLinkClicked: (url) => {
                                if (root.appController && typeof root.appController.openLink === "function") {
                                    root.appController.openLink(url)
                                }
                            }
                        }

                        ClarityLinkText {
                            objectName: "spacePostDescriptionText"
                            visible: Boolean(root.post && root.post.description && String(root.post.description).length > 0)
                            Layout.fillWidth: true
                            plainText: (root.post && root.post.description) ? String(root.post.description) : ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_body
                            lineHeight: 1.5
                            onLinkClicked: (url) => {
                                if (root.appController && typeof root.appController.openLink === "function") {
                                    root.appController.openLink(url)
                                }
                            }
                        }

                        // ---- POST REACTIONS BAR (`WP-M7-2`: interactive chips + picker, toggle-off on active emoji) ----
                        ColumnLayout {
                            visible: root.postId.length > 0 && (root.canReactPost || root.postReactionTotal > 0)
                            objectName: "spacePostReactionsBar"
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Flow {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: {
                                        const seen = ({})
                                        const list = []
                                        for (let i = 0; i < root.postReactionEmojis.length; ++i) {
                                            const e = String(root.postReactionEmojis[i])
                                            if (e.length > 0 && !seen[e]) { seen[e] = true; list.push(e) }
                                        }
                                        if (root.myReactionEmoji.length > 0 && !seen[root.myReactionEmoji]) {
                                            list.push(root.myReactionEmoji)
                                        }
                                        return list
                                    }

                                    Rectangle {
                                        required property string modelData
                                        readonly property bool isMine: root.myReactionEmoji === modelData
                                        objectName: "spacePostReactionChip_" + modelData
                                        Accessible.role: Accessible.Button
                                        Accessible.name: ClarityStrings.spacesPostReact + " " + modelData
                                        Accessible.checked: isMine
                                        implicitHeight: 28
                                        implicitWidth: chipTxt.implicitWidth + ClarityTokens.space_s16
                                        radius: ClarityTokens.radius_capsule
                                        color: isMine ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceRaised
                                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                                        border.color: isMine ? ClarityTokens.accent : ClarityTokens.separator

                                        Text {
                                            id: chipTxt
                                            anchors.centerIn: parent
                                            textFormat: Text.PlainText
                                            text: modelData
                                            color: isMine ? ClarityTokens.accentText : ClarityTokens.textPrimary
                                            font.pixelSize: 16
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            enabled: root.canReactPost
                                            cursorShape: root.canReactPost ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            onClicked: if (root.appController && root.canReactPost) {
                                                root.appController.reactToPost(root.postId, modelData)
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    visible: root.postReactionTotal > 0
                                    objectName: "spacePostReactionTotalBadge"
                                    implicitHeight: 28
                                    implicitWidth: totalReactTxt.implicitWidth + ClarityTokens.space_s16
                                    radius: ClarityTokens.radius_capsule
                                    color: "transparent"

                                    Text {
                                        id: totalReactTxt
                                        anchors.centerIn: parent
                                        textFormat: Text.PlainText
                                        text: root.postReactionTotal === 1
                                              ? qsTr("1 reaction")
                                              : (root.postReactionTotal + " " + ClarityStrings.boardReactions.toLowerCase())
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: Font.DemiBold
                                    }
                                }

                                ClarityButton {
                                    objectName: "spacePostReactBtn"
                                    visible: root.canReactPost
                                    variant: "secondary"
                                    active: root.reactionPickerOpen
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.messageReact
                                    text: ClarityStrings.spacesPostReact
                                    onClicked: root.reactionPickerOpen = !root.reactionPickerOpen
                                }
                            }

                            // Inline Reaction Picker tray (`allowed_reaction_emojis`)
                            Rectangle {
                                objectName: "spacePostReactionPicker"
                                visible: root.reactionPickerOpen && root.canReactPost
                                Layout.preferredHeight: 38
                                Layout.preferredWidth: pickerRow.implicitWidth + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_capsule
                                color: ClarityTokens.surfaceRaised
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.separator

                                RowLayout {
                                    id: pickerRow
                                    anchors.centerIn: parent
                                    spacing: ClarityTokens.space_s4

                                    Repeater {
                                        model: root.allowedReactionEmojis

                                        Rectangle {
                                            required property string modelData
                                            readonly property bool isMine: root.myReactionEmoji === modelData
                                            objectName: "spacePostReactionPick_" + modelData
                                            Accessible.role: Accessible.Button
                                            Accessible.name: modelData
                                            implicitWidth: 30
                                            implicitHeight: 30
                                            radius: 15
                                            color: isMine ? ClarityTokens.surfaceSelected
                                                          : (pickHover.hovered ? ClarityTokens.surfaceHover : "transparent")
                                            border.width: isMine ? 1 : 0
                                            border.color: ClarityTokens.accent

                                            HoverHandler { id: pickHover }

                                            Text {
                                                anchors.centerIn: parent
                                                textFormat: Text.PlainText
                                                text: modelData
                                                font.pixelSize: 15
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    root.reactionPickerOpen = false
                                                    if (root.appController) {
                                                        root.appController.reactToPost(root.postId, modelData)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // ---- TYPED CARD 1: POLL (strictly gated by Rust `shouldShowPollResults` / `shouldShowPollTotal`!) ----
                        Rectangle {
                            visible: root.poll !== null
                            objectName: "spacePollCard"
                            Layout.fillWidth: true
                            implicitHeight: pollCol.implicitHeight + ClarityTokens.space_s24
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            ColumnLayout {
                                id: pollCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s16
                                spacing: ClarityTokens.space_s12

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    ClarityIcon {
                                        iconUrl: ClarityIcons.spacesPoll
                                        size: 16
                                        color: ClarityTokens.accent
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (root.poll && root.poll.question) ? String(root.poll.question) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: Font.DemiBold
                                        wrapMode: Text.Wrap
                                    }
                                }

                                Repeater {
                                    model: (root.poll && root.poll.options) ? root.poll.options : []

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

                                        objectName: "spacePollOption_" + optId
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

                                        // Percentage bar strictly gated by Rust `shouldShowPollResults`!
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
                                                radius: (root.poll && root.poll.allows_multiple) ? 4 : 8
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
                                                objectName: "spacePollOptionResult_" + optId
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

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s12

                                    Text {
                                        objectName: "spacePollFooterMeta"
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: {
                                            if (!root.poll) return ""
                                            if (root.poll.status === "closed") return ClarityStrings.spacesPollClosed
                                            const parts = []
                                            if (root.pollChoicesHint.length > 0) parts.push(root.pollChoicesHint)
                                            if (root.pollHasVoted) parts.push(ClarityStrings.spacesPollVoted)
                                            if (!root.pollShowResults && !root.pollHasVoted) {
                                                parts.push(ClarityStrings.spacesPollResultsHidden)
                                            }
                                            if (root.pollShowTotal && root.pollHasTotal) {
                                                const voteCount = Number(root.poll.total_votes)
                                                parts.push(voteCount === 1
                                                           ? ClarityStrings.spacesPollVotesOne
                                                           : ClarityStrings.format(ClarityStrings.spacesPollVotesMany, { count: voteCount }))
                                            }
                                            return parts.join(" · ")
                                        }
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        wrapMode: Text.Wrap
                                    }

                                    ClarityButton {
                                        objectName: "spacePollSubmitBtn"
                                        visible: root.poll && root.poll.status !== "closed"
                                        variant: "primary"
                                        implicitHeight: 34
                                        enabled: root.pollCanSubmit
                                        text: ClarityStrings.spacesPollSubmit
                                        onClicked: if (root.appController && root.pollCanSubmit) {
                                            root.pollSubmitting = true
                                            root.appController.submitPollVote(root.postId, root.selectedPollOptionIds)
                                        }
                                    }
                                }
                            }
                        }

                        // ---- TYPED CARD 2: CALLOUT & RESPONSES -> ADD RESPONSE + REVIEW MODE ----
                        Rectangle {
                            visible: !root.inReviewMode && (root.responseCount > 0 || root.canRespondToPost)
                            objectName: "spaceCalloutResponsesCard"
                            Layout.fillWidth: true
                            implicitHeight: calloutRow.implicitHeight + ClarityTokens.space_s32
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            RowLayout {
                                id: calloutRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: ClarityTokens.space_s16
                                anchors.rightMargin: ClarityTokens.space_s16
                                spacing: ClarityTokens.space_s8

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 2

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: ClarityStrings.spacesResponses
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: Font.DemiBold
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: root.responseCount === 1
                                              ? ClarityStrings.spacesResponsesOne
                                              : ClarityStrings.format(ClarityStrings.spacesResponsesMany, { count: root.responseCount })
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                ClarityButton {
                                    objectName: "spaceAddResponseBtn"
                                    visible: root.canRespondToPost
                                    Layout.alignment: Qt.AlignVCenter
                                    variant: root.responseCount > 0 ? "secondary" : "primary"
                                    implicitHeight: 34
                                    iconSource: ClarityIcons.actionPlus
                                    text: ClarityStrings.spacesAddResponse
                                    onClicked: if (root.appController) root.appController.openNewResponseComposer(root.postId, "text")
                                }

                                ClarityButton {
                                    objectName: "spaceEnterReviewModeBtn"
                                    visible: root.responseCount > 0
                                    Layout.alignment: Qt.AlignVCenter
                                    variant: "primary"
                                    implicitHeight: 34
                                    text: ClarityStrings.spacesReviewMode
                                    onClicked: if (root.appController) root.appController.enterReviewMode(root.postId)
                                }
                            }
                        }

                        // ---- TYPED CARD 3: DOCUMENT (Memo: `Open beside` default / `Showing beside ✓` + `Open in window`) ----
                        Rectangle {
                            visible: root.doc !== null
                            objectName: "spaceDocumentCard"
                            Layout.fillWidth: true
                            implicitHeight: docCardCol.implicitHeight + ClarityTokens.space_s24
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                            clip: true

                            ColumnLayout {
                                id: docCardCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s16
                                spacing: ClarityTokens.space_s12

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s12

                                    Rectangle {
                                        Layout.preferredWidth: 40
                                        Layout.preferredHeight: 40
                                        radius: ClarityTokens.radius_r10
                                        color: ClarityTokens.surfaceSelected

                                        ClarityIcon {
                                            anchors.centerIn: parent
                                            iconUrl: root.doc ? root.docIconForType(String(root.doc.doc_type)) : ClarityIcons.docMemo
                                            size: 20
                                            color: ClarityTokens.accentText
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 2

                                        Text {
                                            Layout.fillWidth: true
                                            textFormat: Text.PlainText
                                            text: (root.doc && root.doc.title) ? String(root.doc.title) : ""
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_rowTitle
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            textFormat: Text.PlainText
                                            text: root.doc ? root.docKindLabelForType(String(root.doc.doc_type)) : ""
                                            color: ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                        }
                                    }
                                }

                                Flow {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    // Default Memo action: `Open beside` / `Showing beside ✓`
                                    ClarityButton {
                                        objectName: "spaceDockMemoBtn"
                                        visible: root.isMemoDoc
                                        variant: root.isCurrentMemoDocked ? "secondary" : "primary"
                                        active: root.isCurrentMemoDocked
                                        implicitHeight: 34
                                        iconSource: root.isCurrentMemoDocked ? ClarityIcons.actionCheck : ClarityIcons.docMemo
                                        text: root.isCurrentMemoDocked
                                              ? ClarityStrings.spacesMemoShowingBeside
                                              : ClarityStrings.spacesMemoOpenBeside
                                        onClicked: if (root.appController && root.doc) {
                                            if (root.isCurrentMemoDocked) {
                                                root.appController.closeDockedMemo()
                                            } else {
                                                root.appController.dockMemoInSpace(
                                                    String(root.doc.id),
                                                    root.doc.title ? String(root.doc.title) : "",
                                                    root.doc.url ? String(root.doc.url) : "",
                                                    root.commentsRoomId)
                                            }
                                        }
                                    }

                                    ClarityButton {
                                        objectName: "spaceOpenDocumentBtn"
                                        variant: root.isMemoDoc ? "secondary" : "primary"
                                        implicitHeight: 34
                                        iconSource: root.isMemoDoc ? ClarityIcons.messageExternalLink : ""
                                        text: root.isMemoDoc
                                              ? ClarityStrings.spacesMemoPopout
                                              : (root.doc ? root.docActionLabelForType(String(root.doc.doc_type)) : ClarityStrings.officeOpenDocument)
                                        onClicked: if (root.appController && root.doc) {
                                            root.appController.openSpaceDocument(
                                                String(root.doc.id),
                                                String(root.doc.doc_type),
                                                root.doc.title ? String(root.doc.title) : "",
                                                root.doc.url ? String(root.doc.url) : "",
                                                root.commentsRoomId)
                                        }
                                    }
                                }
                            }
                        }

                        // ---- TYPED CARD 4: EVENT ----
                        Rectangle {
                            visible: root.eventInfo !== null
                            objectName: "spaceEventCard"
                            Layout.fillWidth: true
                            implicitHeight: evCol.implicitHeight + ClarityTokens.space_s24
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            ColumnLayout {
                                id: evCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s16
                                spacing: ClarityTokens.space_s4

                                RowLayout {
                                    spacing: ClarityTokens.space_s8
                                    ClarityIcon { iconUrl: ClarityIcons.navCalendar; size: 16; color: ClarityTokens.accent }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: (root.eventInfo && root.eventInfo.starts_at)
                                              ? String(root.eventInfo.starts_at)
                                              : ((root.eventInfo && root.eventInfo.starts_on) ? String(root.eventInfo.starts_on) : "")
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                    }
                                }

                                Text {
                                    visible: Boolean(root.eventInfo && root.eventInfo.location)
                                    textFormat: Text.PlainText
                                    text: (root.eventInfo && root.eventInfo.location) ? String(root.eventInfo.location) : ""
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }
                        }

                        // ---- TYPED CARD 5: LINK / CTA ----
                        Rectangle {
                            visible: root.linkInfo !== null
                            objectName: "spaceLinkCard"
                            Layout.fillWidth: true
                            implicitHeight: lnkRow.implicitHeight + ClarityTokens.space_s24
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            RowLayout {
                                id: lnkRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s16
                                spacing: ClarityTokens.space_s12

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (root.linkInfo && root.linkInfo.title) ? String(root.linkInfo.title) : (root.linkInfo ? String(root.linkInfo.url) : "")
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: Boolean(root.linkInfo && root.linkInfo.description)
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (root.linkInfo && root.linkInfo.description) ? String(root.linkInfo.description) : ""
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        wrapMode: Text.Wrap
                                    }
                                }

                                ClarityButton {
                                    objectName: "spaceLinkOpenBtn"
                                    variant: "secondary"
                                    implicitHeight: 32
                                    iconSource: ClarityIcons.messageExternalLink
                                    text: ClarityStrings.spacesOpenInBrowser
                                    onClicked: if (root.appController && root.linkInfo && root.linkInfo.url) {
                                        root.appController.openLink(String(root.linkInfo.url))
                                    }
                                }
                            }
                        }

                        // ---- TYPED CARD 6: GALLERY ----
                        Flow {
                            visible: root.galleryItems.length > 0
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Repeater {
                                model: root.galleryItems

                                Rectangle {
                                    required property var modelData
                                    width: 160
                                    height: 112
                                    radius: ClarityTokens.radius_r6
                                    color: ClarityTokens.surfaceRaised
                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: ClarityTokens.separator

                                    Text {
                                        anchors.centerIn: parent
                                        width: parent.width - ClarityTokens.space_s16
                                        horizontalAlignment: Text.AlignHCenter
                                        textFormat: Text.PlainText
                                        text: (modelData.alt && String(modelData.alt).length > 0) ? String(modelData.alt) : ClarityStrings.inspectorSharedMedia
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }

                        // ---- TYPED CARD 7: CURATED CONTRIBUTORS & CURATED SPACES ----
                        ColumnLayout {
                            visible: root.curatedContributors.length > 0 || root.curatedSpaces.length > 0
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Flow {
                                visible: root.curatedContributors.length > 0
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: root.curatedContributors

                                    Rectangle {
                                        required property var modelData
                                        implicitHeight: 30
                                        implicitWidth: contribRow.implicitWidth + ClarityTokens.space_s16
                                        radius: ClarityTokens.radius_capsule
                                        color: ClarityTokens.surfaceRaised
                                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                                        border.color: ClarityTokens.separator

                                        Row {
                                            id: contribRow
                                            anchors.centerIn: parent
                                            spacing: ClarityTokens.space_s4

                                            ClarityAvatar {
                                                anchors.verticalCenter: parent.verticalCenter
                                                size: 18
                                                monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "?"
                                                colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 0
                                            }

                                            Text {
                                                anchors.verticalCenter: parent.verticalCenter
                                                textFormat: Text.PlainText
                                                text: modelData.display_name ? String(modelData.display_name) : ""
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                            }
                                        }
                                    }
                                }
                            }

                            Flow {
                                visible: root.curatedSpaces.length > 0
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: root.curatedSpaces

                                    ClarityButton {
                                        required property var modelData
                                        variant: "secondary"
                                        implicitHeight: 30
                                        iconSource: ClarityIcons.navSpaces
                                        text: modelData.display_name ? String(modelData.display_name) : ""
                                        onClicked: if (root.appController && modelData.id) {
                                            root.appController.activateSpaceLens(String(modelData.id))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Docked Native Yjs Memo Split View (Clean 1-row Header: title, ≤3 avatars, save status, Discussion (n), Open in window ↗, ⋯, ×)
                Rectangle {
                    id: dockedMemoPane
                    objectName: "spaceDockedMemoPane"
                    visible: root.hasDockedMemo && root.dockedMemoCtrl !== null
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 360
                    Layout.preferredWidth: root.useCompactReferenceStrip ? root.width : Math.round(root.width * 0.60)
                    color: ClarityTokens.surfaceCanvas

                    Rectangle {
                        visible: !root.useCompactReferenceStrip
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Clarity.hairline(Screen.devicePixelRatio)
                        color: ClarityTokens.separator
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.leftMargin: root.useCompactReferenceStrip ? 0 : 1
                        spacing: 0

                        // Clean 1-row 44 px Docked Memo Header
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 44
                            color: ClarityTokens.surfaceSidebar

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: ClarityTokens.space_s12
                                anchors.rightMargin: ClarityTokens.space_s8
                                spacing: ClarityTokens.space_s8

                                ClarityIcon {
                                    iconUrl: ClarityIcons.docMemo
                                    size: 16
                                    color: ClarityTokens.accent
                                }

                                // Full title priority
                                Text {
                                    objectName: "spaceDockedMemoTitle"
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 80
                                    textFormat: Text.PlainText
                                    text: root.dockedMemoTitle
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                // Up to 3 active collaborator avatars (`MemoDocumentController.collaborators`, Blocker #1!)
                                Row {
                                    objectName: "spaceDockedMemoCollaborators"
                                    visible: Boolean(root.dockedMemoCtrl && root.dockedMemoCtrl.collaborators && root.dockedMemoCtrl.collaborators.length > 0)
                                    spacing: 2

                                    Repeater {
                                        model: (root.dockedMemoCtrl && root.dockedMemoCtrl.collaborators)
                                               ? root.dockedMemoCtrl.collaborators.slice(0, 3) : []

                                        Rectangle {
                                            required property var modelData
                                            width: 22
                                            height: 22
                                            radius: 11
                                            color: (modelData && modelData.color) ? String(modelData.color) : ClarityTokens.accent
                                            border.width: 1.5
                                            border.color: ClarityTokens.surfaceSidebar

                                            Text {
                                                anchors.centerIn: parent
                                                textFormat: Text.PlainText
                                                text: {
                                                    const raw = (modelData && modelData.name) ? String(modelData.name).trim() : "?"
                                                    const parts = raw.split(/\s+/)
                                                    if (parts.length >= 2) {
                                                        return (parts[0].charAt(0) + parts[parts.length - 1].charAt(0)).toUpperCase()
                                                    }
                                                    return raw.slice(0, 2).toUpperCase()
                                                }
                                                color: "#FFFFFF"
                                                font.pixelSize: 9
                                                font.weight: Font.DemiBold
                                            }
                                        }
                                    }
                                }

                                // Calm ADR-0014 Save Status
                                Row {
                                    visible: root.dockedMemoStatusLabel.length > 0
                                    spacing: 4

                                    ClarityIcon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconUrl: root.dockedMemoStatusIcon
                                        size: 13
                                        color: ClarityTokens.textSecondary
                                    }

                                    Text {
                                        objectName: "spaceDockedMemoSaveStatus"
                                        anchors.verticalCenter: parent.verticalCenter
                                        textFormat: Text.PlainText
                                        text: root.dockedMemoStatusLabel
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                // Discussion (n) toggle ALWAYS bound to the docked Memo's own owner room (Blocker #1!)
                                ClarityButton {
                                    objectName: "spaceDockedMemoDiscussionBtn"
                                    visible: root.dockedMemoDiscRoomId.length > 0
                                    variant: "secondary"
                                    active: Boolean(root.appController && root.appController.spaceDiscussionVisible &&
                                                    String(root.appController.spaceDiscussionRoomId || "") === root.dockedMemoDiscRoomId)
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.spacesDiscussion
                                    text: root.dockedMemoDiscCount > 0
                                          ? (ClarityStrings.spacesDiscussion + " (" + root.dockedMemoDiscCount + ")")
                                          : ClarityStrings.spacesDiscussion
                                    onClicked: if (root.appController && typeof root.appController.toggleDockedMemoDiscussion === "function") {
                                        root.appController.toggleDockedMemoDiscussion()
                                    }
                                }

                                // Open in window ↗
                                ClarityButton {
                                    objectName: "spaceDockedMemoPopoutBtn"
                                    variant: "icon"
                                    implicitWidth: 28
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.messageExternalLink
                                    accessibleLabel: ClarityStrings.spacesMemoPopout
                                    ToolTip.visible: hovered
                                    ToolTip.text: ClarityStrings.spacesMemoPopout + " ↗"
                                    onClicked: if (root.appController && typeof root.appController.popOutDockedMemo === "function") {
                                        root.appController.popOutDockedMemo()
                                    }
                                }

                                // `⋯` overflow menu for secondary controls (find, open in browser)
                                ClarityButton {
                                    id: dockedMemoMoreBtn
                                    objectName: "spaceDockedMemoMoreBtn"
                                    variant: "icon"
                                    implicitWidth: 28
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.actionMore
                                    accessibleLabel: ClarityStrings.timelineMoreActions
                                    ToolTip.visible: hovered
                                    ToolTip.text: ClarityStrings.timelineMoreActions
                                    onClicked: dockedMemoOverflowMenu.popup(0, height + 2)

                                    Menu {
                                        id: dockedMemoOverflowMenu

                                        MenuItem {
                                            text: ClarityStrings.memoFind
                                            onTriggered: dockedMemoEditor.openFind()
                                        }

                                        MenuItem {
                                            visible: Boolean(root.dockedMemoCtrl && root.dockedMemoCtrl.browserUrl && String(root.dockedMemoCtrl.browserUrl).length > 0)
                                            height: visible ? implicitHeight : 0
                                            text: ClarityStrings.spacesOpenInBrowser + " ↗"
                                            onTriggered: if (root.appController && root.dockedMemoCtrl) {
                                                root.appController.openExternalUrl(String(root.dockedMemoCtrl.browserUrl))
                                            }
                                        }
                                    }
                                }

                                // `×` close docked Memo
                                ClarityButton {
                                    objectName: "spaceDockedMemoCloseBtn"
                                    variant: "icon"
                                    implicitWidth: 28
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.actionClose
                                    accessibleLabel: ClarityStrings.inspectorClose
                                    onClicked: if (root.appController && typeof root.appController.closeDockedMemo === "function") {
                                        root.appController.closeDockedMemo()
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

                        MemoEditorView {
                            id: dockedMemoEditor
                            objectName: "spaceDockedMemoEditor"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            docController: root.dockedMemoCtrl
                        }
                    }
                }
            }
        }
    }

    // Native Delete Post confirmation modal (`WP-M7-2`)
    Rectangle {
        id: deleteConfirmOverlay
        objectName: "spacePostDeleteConfirmDialog"
        visible: root.deleteConfirmOpen
        focus: visible
        anchors.fill: parent
        z: 50
        color: Qt.rgba(0, 0, 0, ClarityTokens.isDark ? 0.52 : 0.32)

        onVisibleChanged: if (visible) Qt.callLater(function() { deleteConfirmOverlay.forceActiveFocus() })
        Keys.onEscapePressed: root.deleteConfirmOpen = false

        MouseArea {
            anchors.fill: parent
            onClicked: root.deleteConfirmOpen = false
        }

        Rectangle {
            anchors.centerIn: parent
            width: Math.min(380, root.width - 48)
            implicitHeight: delConfirmCol.implicitHeight + ClarityTokens.space_s32
            radius: ClarityTokens.radius_r14
            color: ClarityTokens.surfaceCanvas
            border.width: Clarity.hairline(Screen.devicePixelRatio)
            border.color: ClarityTokens.separator

            MouseArea { anchors.fill: parent }

            ColumnLayout {
                id: delConfirmCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s12

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesPostDelete
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: Font.DemiBold
                }

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesPostDeleteConfirm
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    wrapMode: Text.Wrap
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Item { Layout.fillWidth: true }

                    ClarityButton {
                        objectName: "spacePostDeleteCancelBtn"
                        variant: "secondary"
                        implicitHeight: 32
                        text: ClarityStrings.signinCancel
                        onClicked: root.deleteConfirmOpen = false
                    }

                    ClarityButton {
                        objectName: "spacePostDeleteConfirmBtn"
                        variant: "destructive"
                        implicitHeight: 32
                        text: ClarityStrings.spacesPostDelete
                        onClicked: {
                            root.deleteConfirmOpen = false
                            if (root.appController && root.postId.length > 0) {
                                root.appController.deletePost(root.postId)
                            }
                        }
                    }
                }
            }
        }
    }
}
