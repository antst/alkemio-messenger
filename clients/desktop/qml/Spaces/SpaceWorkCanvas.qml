import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity
import Alkemio.App

// Spaces Column 3 Active Work Canvas (`ADR-0018`):
// - Zero Space homepage: when no lens is active, shows calm Continue Working & Pinned quick-launch.
// - Updates scope: live on-demand Space Updates timeline + composer.
// - Review Mode: structured Response Reader (`Previous / Next`, Quote in discussion, Comments).
// - Post Reader: typed cards for Poll (explicit Submit button enforcing min/max!), Callout & Responses,
//   Documents (Memo / Whiteboard / Collabora Office WOPI), Event, Link, Gallery, Curated lists.
// - Explicit `textFormat: Text.PlainText` on ALL untrusted user/server text.
Rectangle {
    id: root
    objectName: "spaceWorkCanvas"

    property var appController: null

    readonly property string activeLensId: (appController && appController.activeSpaceLensId) ? appController.activeSpaceLensId : ""
    readonly property bool hasActiveLens: activeLensId.length > 0
    readonly property string currentScope: (appController && appController.spaceScope) ? appController.spaceScope : "all"
    readonly property bool inReviewMode: Boolean(appController && appController.spaceReviewMode)
    readonly property var post: inReviewMode
        ? ((appController && appController.activeResponseDetail) ? appController.activeResponseDetail : ({}))
        : ((appController && appController.activePostDetail) ? appController.activePostDetail : ({}))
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
    readonly property var dockedMemoCtrl: (appController && appController.dockedMemoController) ? appController.dockedMemoController : null
    readonly property bool isCurrentMemoDocked: Boolean(isMemoDoc && doc && doc.id && dockedMemoId === String(doc.id))

    // Inline Poll local selection (NEVER auto-votes on click — requires explicit Submit button!)
    property var selectedPollOptionIds: []
    property bool pollSubmitting: false

    onPostIdChanged: {
        syncPollSelectionFromPost()
    }
    onPostChanged: {
        syncPollSelectionFromPost()
    }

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

        // ---- STATE 1: NO ACTIVE LENS (Calm Continue Working & Pinned Switcher Workbench) ----
        Flickable {
            visible: !root.hasActiveLens
            objectName: "spacesSwitcherCanvas"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: switcherOverviewCol.implicitHeight + ClarityTokens.space_s32 * 2
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: switcherOverviewCol
                anchors.horizontalCenter: parent.horizontalCenter
                y: ClarityTokens.space_s32
                width: Math.min(680, Math.max(300, parent.width - ClarityTokens.space_s32 * 2))
                spacing: ClarityTokens.space_s24

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    Text {
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesContinueWorking
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title + 2
                        font.weight: ClarityTokens.fontWeight_title
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesAllMySpaces
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                    }
                }

                // Continue Working cards
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Repeater {
                        model: (root.appController && root.appController.continueWorkingItems) ? root.appController.continueWorkingItems : []

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: cwCardRow.implicitHeight + ClarityTokens.space_s20
                            radius: ClarityTokens.radius_r10
                            color: cwCardHover.hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            HoverHandler { id: cwCardHover }

                            RowLayout {
                                id: cwCardRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s12
                                spacing: ClarityTokens.space_s12

                                Rectangle {
                                    Layout.preferredWidth: 36
                                    Layout.preferredHeight: 36
                                    radius: ClarityTokens.radius_r6
                                    color: ClarityTokens.surfaceSelected

                                    ClarityIcon {
                                        anchors.centerIn: parent
                                        iconUrl: modelData.kind === "whiteboard" ? ClarityIcons.docWhiteboard
                                                 : (modelData.kind === "office_doc" ? ClarityIcons.docOfficeSheet : ClarityIcons.docMemo)
                                        size: 18
                                        color: ClarityTokens.accent
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.title ? String(modelData.title) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: modelData.space_title && String(modelData.space_title).length > 0
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.space_title ? String(modelData.space_title) : ""
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }

                                ClarityIcon {
                                    iconUrl: ClarityIcons.actionChevronRight
                                    size: 16
                                    color: ClarityTokens.textTertiary
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController) root.appController.openContinueWorkingItem(modelData)
                            }
                        }
                    }
                }
            }
        }

        // ---- STATE 2: SPACE UPDATES LIVE TIMELINE (on-demand RoomInterest) ----
        ColumnLayout {
            visible: root.hasActiveLens && root.currentScope === "updates"
            objectName: "spacesUpdatesCanvas"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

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
                visible: Boolean(root.appController && root.appController.spaceUpdatesRoomId.length > 0)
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
                        placeholderText: ClarityStrings.spacesScopeUpdates + "…"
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

        // ---- STATE 3: POST / RESPONSE READER CANVAS ----
        ColumnLayout {
            visible: root.hasActiveLens && root.currentScope !== "updates"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Top Reader Bar (52 px)
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: ClarityTokens.layout_headerHeight

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s24
                    anchors.rightMargin: ClarityTokens.space_s16
                    spacing: ClarityTokens.space_s8

                    // Review Mode Previous / Next stepper
                    ClarityButton {
                        visible: root.inReviewMode
                        objectName: "spaceReviewPrevBtn"
                        variant: "secondary"
                        implicitHeight: 30
                        iconSource: ClarityIcons.actionChevronLeft
                        enabled: Boolean(root.appController && root.appController.activeResponseIndex > 0)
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

                    // Optional Docked Memo toggle in Top Reader Bar (`Ctrl+\`)
                    ClarityButton {
                        objectName: "spaceHeaderDockMemoBtn"
                        visible: root.isMemoDoc
                        variant: "secondary"
                        active: root.isCurrentMemoDocked
                        implicitHeight: 32
                        iconSource: ClarityIcons.docMemo
                        text: ClarityStrings.spacesMemoDock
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

                    // Quote in discussion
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
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                Flickable {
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
                    width: Math.min(720, Math.max(300, parent.width - ClarityTokens.space_s32 * 2))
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

                    // Title + Tagline + Description (ALL PlainText!)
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

                    // ---- TYPED CARD 1: POLL (enforces min_choices/max_choices/allows_multiple + explicit Submit!) ----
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
                                    readonly property int pct: modelData.percentage !== undefined ? Number(modelData.percentage) : 0

                                    objectName: "spacePollOption_" + optId
                                    Layout.fillWidth: true
                                    implicitHeight: 44
                                    radius: ClarityTokens.radius_r6
                                    color: isChosen ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceCanvas
                                    border.width: isChosen ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: isChosen ? ClarityTokens.accent : ClarityTokens.separator
                                    clip: true

                                    // Subtle percentage fill bar
                                    Rectangle {
                                        visible: pct > 0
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
                                            visible: modelData.votes !== undefined
                                            textFormat: Text.PlainText
                                            text: String(pct) + "% (" + String(modelData.votes) + ")"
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
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: {
                                        if (!root.poll) return ""
                                        if (root.poll.status === "closed") return ClarityStrings.spacesPollClosed
                                        const voteCount = root.poll.total_votes !== undefined ? Number(root.poll.total_votes) : 0
                                        const votesTxt = voteCount === 1
                                                         ? ClarityStrings.spacesPollVotesOne
                                                         : ClarityStrings.format(ClarityStrings.spacesPollVotesMany, { count: voteCount })
                                        const parts = []
                                        if (root.pollChoicesHint.length > 0) parts.push(root.pollChoicesHint)
                                        if (root.poll.my_votes && root.poll.my_votes.length > 0) {
                                            parts.push(ClarityStrings.spacesPollVoted)
                                        }
                                        parts.push(votesTxt)
                                        return parts.join(" · ")
                                    }
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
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

                    // ---- TYPED CARD 2: CALLOUT & RESPONSES -> REVIEW MODE ----
                    Rectangle {
                        visible: !root.inReviewMode && root.responseCount > 0
                        objectName: "spaceCalloutResponsesCard"
                        Layout.fillWidth: true
                        implicitHeight: calloutRow.implicitHeight + ClarityTokens.space_s24
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: ClarityTokens.separator

                        RowLayout {
                            id: calloutRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s16
                            spacing: ClarityTokens.space_s12

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                Text {
                                    textFormat: Text.PlainText
                                    text: ClarityStrings.spacesResponses
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                                    font.weight: Font.DemiBold
                                }

                                Text {
                                    textFormat: Text.PlainText
                                    text: root.responseCount === 1
                                          ? ClarityStrings.spacesResponsesOne
                                          : ClarityStrings.format(ClarityStrings.spacesResponsesMany, { count: root.responseCount })
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                }
                            }

                            ClarityButton {
                                objectName: "spaceEnterReviewModeBtn"
                                variant: "primary"
                                implicitHeight: 34
                                text: ClarityStrings.spacesReviewMode
                                onClicked: if (root.appController) root.appController.enterReviewMode(root.postId)
                            }
                        }
                    }

                    // ---- TYPED CARD 3: DOCUMENT (Memo / Whiteboard / Collabora Office WOPI / PDF) ----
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

                                ClarityButton {
                                    objectName: "spaceDockMemoBtn"
                                    visible: root.isMemoDoc
                                    variant: "secondary"
                                    active: root.isCurrentMemoDocked
                                    implicitHeight: 34
                                    iconSource: ClarityIcons.docMemo
                                    text: ClarityStrings.spacesMemoDock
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
                                    variant: "primary"
                                    implicitHeight: 34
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

            // Optional Docked Native Yjs Memo Split View (`WP-M7-1d`, `Ctrl+\`)
            Rectangle {
                id: dockedMemoPane
                objectName: "spaceDockedMemoPane"
                visible: root.hasDockedMemo && root.dockedMemoCtrl !== null
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumWidth: 380
                Layout.preferredWidth: Math.round(root.width * 0.60)
                color: ClarityTokens.surfaceCanvas

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 1
                    spacing: 0

                    // Compact 44 px Docked Memo Header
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

                            Text {
                                objectName: "spaceDockedMemoTitle"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: root.dockedMemoTitle
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_rowTitle
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            ClarityButton {
                                objectName: "spaceDockedMemoPopoutBtn"
                                variant: "secondary"
                                implicitHeight: 28
                                iconSource: ClarityIcons.messageExternalLink
                                text: ClarityStrings.spacesMemoPopout
                                onClicked: if (root.appController && typeof root.appController.popOutDockedMemo === "function") {
                                    root.appController.popOutDockedMemo()
                                }
                            }

                            ClarityButton {
                                objectName: "spaceDockedMemoCloseBtn"
                                variant: "icon"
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
}
