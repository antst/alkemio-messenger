import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Spaces Column 2 Sidebar (`docs/SPACES-UX-CONCEPT.md` §3 & §3.2):
// - Sidebar-only Switcher (`showSwitcher`): `Continue working`, `Pinned`, and `Other Spaces`
//   (`All my Spaces` only when there are no pins). Pin icon shows STATE (filled/accent when pinned,
//   NEVER crossed-out unpin). Switching here when a Space is active leaves the canvas item open!
// - Active Space Lens: single-row `All · Posts · Docs · Updates` chips, deduplicated `Needs you (n)`
//   band (up to 3 rows + `+N more`, omitted when 0) above `This stage` (stage selector as header,
//   authored order, omitting stage label on rows unless `All stages` selected).
// - Review Mode: `Review · <title> · 2 / 3 ×` header + response queue; restores working-list scroll on exit.
Rectangle {
    id: root
    objectName: "spacesSidebarPane"

    property var appController: null
    property bool needsYouExpanded: false
    property real savedWorkingListContentY: 0

    readonly property string activeLensId: (appController && appController.activeSpaceLensId) ? appController.activeSpaceLensId : ""
    readonly property bool hasActiveLens: activeLensId.length > 0
    readonly property bool isForumActive: Boolean(appController && appController.forumActive)
    readonly property bool forumAvailable: Boolean(appController && appController.forumAvailable)
    readonly property bool showSwitcher: !isForumActive && (!hasActiveLens || Boolean(appController && appController.spacesSwitcherOpen))
    readonly property var detail: (appController && appController.activeSpaceDetail) ? appController.activeSpaceDetail : ({})
    readonly property var summary: (detail && detail.summary) ? detail.summary : ({})
    readonly property var spaceCan: (detail && detail.can) ? detail.can : ({})
    readonly property bool canCreatePost: Boolean(spaceCan && spaceCan.create_post)
    readonly property bool canCreateDocument: Boolean(spaceCan && spaceCan.create_document)
    readonly property var spaceDrafts: (appController && appController.spaceDrafts) ? appController.spaceDrafts : []
    readonly property var forumCategories: (appController && appController.forumCategories) ? appController.forumCategories : []
    readonly property string activeForumCategoryId: (appController && appController.activeForumCategoryId) ? String(appController.activeForumCategoryId) : ""
    readonly property var activeForumCategory: (appController && appController.activeForumCategory) ? appController.activeForumCategory : ({})
    readonly property var activeForumPosts: (appController && appController.activeForumPosts) ? appController.activeForumPosts : []
    readonly property string activeSpaceName: summary.display_name ? String(summary.display_name) : ""
    readonly property string currentScope: (appController && appController.spaceScope) ? appController.spaceScope : "all"
    readonly property string activeStageId: (appController && appController.activeSpaceStageId) ? appController.activeSpaceStageId : ""
    readonly property var visibleStages: (appController && appController.spaceVisibleStages) ? appController.spaceVisibleStages : []
    readonly property bool inReviewMode: Boolean(appController && appController.spaceReviewMode)
    readonly property var mySpaces: (appController && appController.mySpaces) ? appController.mySpaces : []
    readonly property var pinnedSpaces: (appController && appController.pinnedSpaces) ? appController.pinnedSpaces : []
    readonly property var otherSpaces: {
        if (appController && appController.otherSpaces !== undefined) return appController.otherSpaces
        const out = []
        for (let i = 0; i < mySpaces.length; ++i) {
            if (mySpaces[i] && !mySpaces[i].is_pinned_local) out.push(mySpaces[i])
        }
        return out
    }
    readonly property var continueWorking: (appController && appController.continueWorkingItems) ? appController.continueWorkingItems : []
    readonly property var needsYouItems: (appController && appController.spaceNeedsYouItems) ? appController.spaceNeedsYouItems : []
    readonly property var workingPosts: (appController && appController.spaceWorkingListPosts !== undefined)
                                        ? appController.spaceWorkingListPosts
                                        : ((appController && appController.spacePosts) ? appController.spacePosts : [])
    readonly property var responses: (appController && appController.activePostResponses) ? appController.activePostResponses : []
    readonly property string activeCalloutTitle:
        (appController && appController.activePostDetail && appController.activePostDetail.title)
        ? String(appController.activePostDetail.title) : ""

    onInReviewModeChanged: {
        if (inReviewMode) {
            savedWorkingListContentY = workingListFlick.contentY
        } else {
            Qt.callLater(function() {
                const maxY = Math.max(0, workingListFlick.contentHeight - workingListFlick.height)
                workingListFlick.contentY = Math.min(savedWorkingListContentY, maxY)
            })
        }
    }

    // Virtualized flat row descriptors for the Spaces Switcher ListView (`linux-spaces-virtualize`):
    // returning `[]` when hidden + instantiating only visible rows in `ListView` keeps switching
    // instant (< 10 ms) even with 500+ Spaces.
    readonly property var switcherEntries: {
        if (!root.showSwitcher) return []
        const rows = []
        const cw = root.continueWorking || []
        if (cw.length > 0) {
            rows.push({
                kind: "section",
                objName: "spacesSectionContinueWorking",
                label: ClarityStrings.spacesContinueWorking.toUpperCase(),
                topPad: 0
            })
            for (let i = 0; i < cw.length; ++i) {
                rows.push({ kind: "continue", item: cw[i] })
            }
        }
        const pinned = root.pinnedSpaces || []
        if (pinned.length > 0) {
            rows.push({
                kind: "section",
                objName: "spacesSectionPinned",
                label: ClarityStrings.spacesPinned.toUpperCase(),
                topPad: rows.length > 0 ? ClarityTokens.space_s12 : 0
            })
            for (let i = 0; i < pinned.length; ++i) {
                rows.push({ kind: "pinned", item: pinned[i] })
            }
        }
        const other = root.otherSpaces || []
        const myAll = root.mySpaces || []
        if (other.length > 0 || myAll.length === 0) {
            rows.push({
                kind: "section",
                objName: "spacesSectionOtherOrAll",
                label: (pinned.length > 0
                        ? ClarityStrings.spacesOtherSpaces
                        : ClarityStrings.spacesAllMySpaces).toUpperCase(),
                topPad: rows.length > 0 ? ClarityTokens.space_s12 : 0
            })
            for (let i = 0; i < other.length; ++i) {
                rows.push({ kind: "other", item: other[i] })
            }
            if (myAll.length === 0) {
                rows.push({ kind: "empty" })
            }
        }
        if (root.forumAvailable) {
            rows.push({
                kind: "forum",
                topPad: rows.length > 0 ? ClarityTokens.space_s12 : 0
            })
        }
        return rows
    }

    onActiveLensIdChanged: {
        needsYouExpanded = false
        savedWorkingListContentY = 0
    }

    function iconForPost(post) {
        if (!post) return ClarityIcons.docMemo
        const ck = post.content_kind ? String(post.content_kind) : ""
        if (ck === "poll") return ClarityIcons.spacesPoll
        if (ck === "event") return ClarityIcons.navCalendar
        if (ck === "cta") return ClarityIcons.messageExternalLink
        if (ck === "gallery") return ClarityIcons.composerImage
        if (ck === "document" && post.document) {
            const dt = post.document.doc_type ? String(post.document.doc_type) : ""
            if (dt === "whiteboard") return ClarityIcons.docWhiteboard
            if (dt === "office_text") return ClarityIcons.docOfficeText
            if (dt === "office_sheet") return ClarityIcons.docOfficeSheet
            if (dt === "office_slides") return ClarityIcons.docOfficeSlides
            if (dt === "office_drawing") return ClarityIcons.docOfficeDrawing
            if (dt === "pdf") return ClarityIcons.composerFile
            return ClarityIcons.docMemo
        }
        return post.response_count > 0 ? ClarityIcons.spacesDiscussion : ClarityIcons.docMemo
    }

    function iconForContinueItem(it) {
        if (!it) return ClarityIcons.docMemo
        const k = it.kind ? String(it.kind) : ""
        if (k === "whiteboard") return ClarityIcons.docWhiteboard
        if (k === "office_doc") return ClarityIcons.docOfficeSheet
        if (k === "pdf") return ClarityIcons.composerFile
        if (k === "space") return ClarityIcons.navSpaces
        return ClarityIcons.docMemo
    }

    function pollVotesLabel(post) {
        if (!post || post.content_kind !== "poll" || !post.poll) return ""
        const poll = post.poll
        const hasVoted = Boolean(poll.my_votes && poll.my_votes.length > 0)
        const vis = poll.results_visibility ? String(poll.results_visibility) : "visible"
        const hasTotal = poll.total_votes !== undefined && poll.total_votes !== null
        const canShowTotal = (root.appController && typeof root.appController.shouldShowPollTotal === "function")
                             ? root.appController.shouldShowPollTotal(hasVoted, vis, hasTotal)
                             : (hasTotal && (hasVoted || vis !== "hidden"))
        if (!canShowTotal) return ""
        const vc = Number(poll.total_votes)
        return vc === 1
               ? ClarityStrings.spacesPollVotesOne
               : ClarityStrings.format(ClarityStrings.spacesPollVotesMany, { count: vc })
    }

    // V4 / Opus #16: Compute the exact choice hint from Rust `evaluatePollSelection` (NEVER hard-code "Choose 1"!)
    function pollChoicesHintForPost(post) {
        if (!post || !post.poll) return ""
        const poll = post.poll
        if (poll.status === "closed") return ClarityStrings.spacesPollClosed
        const minC = (poll.min_choices !== undefined && poll.min_choices !== null) ? Number(poll.min_choices) : 1
        const maxC = (poll.max_choices !== undefined && poll.max_choices !== null) ? Number(poll.max_choices) : 0
        const allowsMulti = Boolean(poll.allows_multiple)
        let ev = { effectiveMin: Math.max(1, minC), effectiveMax: allowsMulti ? maxC : 1, hintKind: "exact_one" }
        if (root.appController && typeof root.appController.evaluatePollSelection === "function") {
            ev = root.appController.evaluatePollSelection(minC, maxC, allowsMulti, 0)
        } else {
            if (!allowsMulti || ev.effectiveMax === 1) ev.hintKind = "exact_one"
            else if (ev.effectiveMax === 0) ev.hintKind = "at_least"
            else if (ev.effectiveMax === ev.effectiveMin) ev.hintKind = "exact_count"
            else ev.hintKind = "range"
        }
        if (ev.hintKind === "exact_one") return ClarityStrings.spacesPollChooseOne
        if (ev.hintKind === "exact_count") {
            return ClarityStrings.format(ClarityStrings.spacesPollChooseExact, { count: ev.effectiveMin })
        }
        if (ev.hintKind === "range") {
            return ClarityStrings.format(ClarityStrings.spacesPollChooseRange, {
                min: ev.effectiveMin, max: ev.effectiveMax
            })
        }
        return ClarityStrings.format(ClarityStrings.spacesPollChooseAtLeast, { min: ev.effectiveMin })
    }

    // Group working-list posts under stage headings in authored stage order when `All stages` is selected (`§3`).
    readonly property var groupedWorkingEntries: {
        const list = root.workingPosts || []
        if (root.activeStageId.length > 0) {
            const flat = []
            for (let i = 0; i < list.length; ++i) {
                flat.push({ entryType: "post", post: list[i] })
            }
            return flat
        }
        const stageIdByName = ({})
        const stages = root.visibleStages || []
        for (let s = 0; s < stages.length; ++s) {
            const st = stages[s]
            const sid = st && st.id ? String(st.id) : ""
            const sname = st && st.name ? String(st.name) : ""
            if (sid.length > 0 && sname.length > 0) {
                stageIdByName[sname] = sid
            }
        }
        const byStageId = ({})
        const ungrouped = []
        for (let i = 0; i < list.length; ++i) {
            const p = list[i]
            let sid = p && p.stage_id ? String(p.stage_id) : ""
            if (sid.length === 0 && p && p.stage_name) {
                sid = stageIdByName[String(p.stage_name)] || ""
            }
            if (sid.length > 0) {
                if (!byStageId[sid]) byStageId[sid] = []
                byStageId[sid].push(p)
            } else {
                ungrouped.push(p)
            }
        }
        const out = []
        const seenStageIds = ({})
        for (let s = 0; s < stages.length; ++s) {
            const st = stages[s]
            const sid = st && st.id ? String(st.id) : ""
            const sname = st && st.name ? String(st.name) : ""
            const bucket = sid.length > 0 ? byStageId[sid] : null
            if (bucket && bucket.length > 0) {
                seenStageIds[sid] = true
                if (sname.length > 0) {
                    out.push({ entryType: "stage_header", stageId: sid, stageName: sname })
                }
                for (let j = 0; j < bucket.length; ++j) {
                    out.push({ entryType: "post", post: bucket[j] })
                }
            }
        }
        for (let i = 0; i < list.length; ++i) {
            const p = list[i]
            const sid = p && p.stage_id ? String(p.stage_id) : ""
            if (sid.length > 0 && !seenStageIds[sid]) {
                seenStageIds[sid] = true
                const sname = p.stage_name ? String(p.stage_name) : ""
                if (sname.length > 0) {
                    out.push({ entryType: "stage_header", stageId: sid, stageName: sname })
                }
                const bucket = byStageId[sid] || []
                for (let j = 0; j < bucket.length; ++j) {
                    out.push({ entryType: "post", post: bucket[j] })
                }
            }
        }
        for (let k = 0; k < ungrouped.length; ++k) {
            out.push({ entryType: "post", post: ungrouped[k] })
        }
        return out
    }

    function subMetaForPost(post, includeStageName) {
        if (!post) return ""
        const parts = []
        if (includeStageName && post.stage_name && String(post.stage_name).length > 0) {
            parts.push(String(post.stage_name))
        }
        if (post.response_count && Number(post.response_count) > 0) {
            const rc = Number(post.response_count)
            parts.push(rc === 1 ? ClarityStrings.spacesResponsesOne
                                : ClarityStrings.format(ClarityStrings.spacesResponsesMany, { count: rc }))
        }
        const pollTxt = pollVotesLabel(post)
        if (pollTxt.length > 0) {
            parts.push(pollTxt)
        }
        return parts.join(" · ")
    }

    readonly property string stageHeaderLabel: {
        if (!root.activeStageId || root.activeStageId.length === 0) {
            return ClarityStrings.spacesAllStages
        }
        for (let i = 0; i < root.visibleStages.length; ++i) {
            const st = root.visibleStages[i]
            if (st && String(st.id) === root.activeStageId) {
                const name = st.name ? String(st.name) : ClarityStrings.spacesThisStage
                return ClarityStrings.spacesThisStage + " · " + name
            }
        }
        return ClarityStrings.spacesThisStage
    }

    color: ClarityTokens.surfaceSidebar

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            // Switcher Header (cold launch OR sidebar-only Switcher toggled while a Space is active)
            // Switcher Header (`Spaces` + Search + Close)
            RowLayout {
                visible: root.showSwitcher
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                    elide: Text.ElideRight
                }

                ClarityButton {
                    objectName: "spacesSwitcherSearchBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionSearch
                    accessibleLabel: ClarityStrings.chatlistSearchPlaceholder
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesSearchAllPlaceholder
                    onClicked: if (root.appController) root.appController.openSpaceSearch("all")
                }

                // When toggled over an active Space, allow returning cleanly to the Space's working list
                ClarityButton {
                    objectName: "spacesCloseSwitcherBtn"
                    visible: root.hasActiveLens
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController && typeof root.appController.closeSpacesSidebarSwitcher === "function") {
                        root.appController.closeSpacesSidebarSwitcher()
                    }

                    ToolTip {
                        id: closeSwitcherToolTip
                        objectName: "spacesCloseSwitcherToolTip"
                        visible: parent.hovered && text.length > 0
                        text: root.activeSpaceName
                        padding: ClarityTokens.space_s8
                        contentItem: Text {
                            textFormat: Text.PlainText
                            text: closeSwitcherToolTip.text
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }
                        background: Rectangle {
                            radius: ClarityTokens.radius_r6
                            color: ClarityTokens.surfaceRaised
                            border.width: 1
                            border.color: ClarityTokens.separator
                        }
                    }
                }
            }

            // Platform Forum Header (`‹ Forum` + `+ New discussion`)
            RowLayout {
                visible: root.isForumActive
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s4

                ClarityButton {
                    objectName: "spacesForumBackBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    iconSource: ClarityIcons.actionChevronLeft
                    accessibleLabel: ClarityStrings.spacesTitle
                    onClicked: if (root.appController) root.appController.closePlatformForum()
                }

                Text {
                    objectName: "spacesForumHeaderTitle"
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesForumTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_title
                    elide: Text.ElideRight
                }

                ClarityButton {
                    objectName: "spacesForumNewDiscussionBtn"
                    visible: Boolean(root.activeForumCategory && root.activeForumCategory.can_create_post)
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    iconSource: ClarityIcons.actionPlus
                    accessibleLabel: ClarityStrings.spacesForumNewDiscussion
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesForumNewDiscussion
                    onClicked: if (root.appController) root.appController.openNewForumDiscussionComposer(root.activeForumCategoryId)
                }
            }

            // Active Space Lens Header (`‹` Switcher; `<Space Name> ⌄` Outline; `+` Create; Search; Outline)
            RowLayout {
                visible: !root.showSwitcher && !root.isForumActive
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s2

                ClarityButton {
                    objectName: "spacesClearLensBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionChevronLeft
                    accessibleLabel: ClarityStrings.spacesTitle
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesTitle
                    onClicked: {
                        if (!root.appController) return
                        if (typeof root.appController.openSpacesSidebarSwitcher === "function") {
                            root.appController.openSpacesSidebarSwitcher()
                        } else {
                            root.appController.clearSpaceLens()
                        }
                    }
                }

                Rectangle {
                    id: lensTitleBtn
                    objectName: "spacesLensOutlineTrigger"
                    Layout.fillWidth: true
                    Layout.preferredHeight: 34
                    radius: ClarityTokens.radius_r6
                    color: lensTitleHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                    HoverHandler { id: lensTitleHover }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s4
                        spacing: ClarityTokens.space_s4

                        Text {
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: root.activeSpaceName
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_rowTitle
                            font.weight: ClarityTokens.fontWeight_title
                            elide: Text.ElideRight
                        }

                        ClarityIcon {
                            iconUrl: ClarityIcons.actionChevronDown
                            size: 14
                            color: ClarityTokens.textSecondary
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.appController) root.appController.openSpaceOutline()
                    }
                }

                // `+` Quick-create menu (`WP-M7-2`)
                ClarityButton {
                    id: quickCreateBtn
                    objectName: "spacesQuickCreateBtn"
                    visible: root.canCreatePost || root.canCreateDocument
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionPlus
                    accessibleLabel: ClarityStrings.spacesQuickCreate
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesQuickCreate
                    onClicked: quickCreateMenu.open()

                    Menu {
                        id: quickCreateMenu
                        objectName: "spacesQuickCreateMenu"
                        y: quickCreateBtn.height + 4

                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateTextPost
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("text")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateLinkPost
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("link")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateMemo
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("memo")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateWhiteboard
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("whiteboard")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateOfficeDoc
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("office_text")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateOfficeSheet
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("office_sheet")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateOfficeSlides
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("office_slides")
                        }
                        MenuItem {
                            visible: root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.officeTypeDrawing
                            onTriggered: if (root.appController) root.appController.openNewPostComposer("office_drawing")
                        }
                        MenuItem {
                            visible: root.canCreateDocument && !root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateMemo
                            onTriggered: if (root.appController) root.appController.createStandaloneDocument("memo", ClarityStrings.spacesCreateMemo)
                        }
                        MenuItem {
                            visible: root.canCreateDocument && !root.canCreatePost
                            height: visible ? implicitHeight : 0
                            text: ClarityStrings.spacesCreateWhiteboard
                            onTriggered: if (root.appController) root.appController.createStandaloneDocument("whiteboard", ClarityStrings.spacesCreateWhiteboard)
                        }
                    }
                }

                // Scoped Space search trigger (`WP-M7-2`)
                ClarityButton {
                    objectName: "spacesLensSearchBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionSearch
                    accessibleLabel: ClarityStrings.chatlistSearchPlaceholder
                    onClicked: if (root.appController) root.appController.openSpaceSearch("space")

                    ToolTip {
                        id: lensSearchToolTip
                        objectName: "spacesLensSearchToolTip"
                        visible: parent.hovered && text.length > 0
                        text: ClarityStrings.format(ClarityStrings.spacesSearchPlaceholder, { space: root.activeSpaceName })
                        padding: ClarityTokens.space_s8
                        contentItem: Text {
                            textFormat: Text.PlainText
                            text: lensSearchToolTip.text
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }
                        background: Rectangle {
                            radius: ClarityTokens.radius_r6
                            color: ClarityTokens.surfaceRaised
                            border.width: 1
                            border.color: ClarityTokens.separator
                        }
                    }
                }

                ClarityButton {
                    objectName: "spacesHeaderOutlineBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    active: Boolean(root.appController && root.appController.spaceOutlineVisible)
                    iconSource: ClarityIcons.spacesOutline
                    accessibleLabel: ClarityStrings.spacesOutline
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesOutline
                    onClicked: if (root.appController) {
                        root.appController.spaceOutlineVisible = !root.appController.spaceOutlineVisible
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

        // ---- MODE A: VIRTUALIZED PERSONAL SPACES SWITCHER (cold launch OR sidebar-only Switcher) ----
        ListView {
            id: spacesSwitcherList
            visible: root.showSwitcher
            objectName: "spacesSwitcherList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            cacheBuffer: 240
            topMargin: ClarityTokens.space_s12
            bottomMargin: ClarityTokens.space_s12
            spacing: ClarityTokens.space_s4
            model: root.switcherEntries

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            delegate: Loader {
                id: switcherRowLoader
                required property var modelData
                readonly property var entry: modelData
                x: ClarityTokens.space_s12
                width: Math.max(0, spacesSwitcherList.width - ClarityTokens.space_s24)
                height: item ? item.implicitHeight : 0
                sourceComponent: {
                    if (!entry) return null
                    if (entry.kind === "section") return switcherSectionComp
                    if (entry.kind === "continue") return switcherContinueComp
                    if (entry.kind === "pinned") return switcherPinnedComp
                    if (entry.kind === "other") return switcherOtherComp
                    if (entry.kind === "empty") return switcherEmptyComp
                    if (entry.kind === "forum") return switcherForumComp
                    return null
                }
            }

            Component {
                id: switcherSectionComp
                Item {
                    readonly property var entry: parent ? parent.entry : ({})
                    readonly property int topPad: (entry && entry.topPad !== undefined) ? Number(entry.topPad) : 0
                    width: parent ? parent.width : 0
                    implicitHeight: topPad + secTxt.implicitHeight

                    Text {
                        id: secTxt
                        objectName: (entry && entry.objName) ? String(entry.objName) : ""
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: topPad
                        textFormat: Text.PlainText
                        text: (entry && entry.label) ? String(entry.label) : ""
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                        elide: Text.ElideRight
                    }
                }
            }

            Component {
                id: switcherContinueComp
                Rectangle {
                    readonly property var entry: parent ? parent.entry : ({})
                    readonly property var itemData: (entry && entry.item) ? entry.item : ({})
                    width: parent ? parent.width : 0
                    implicitHeight: cwRow.implicitHeight + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_r6
                    color: cwHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                    HoverHandler { id: cwHover }

                    RowLayout {
                        id: cwRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            iconUrl: root.iconForContinueItem(itemData)
                            size: 16
                            color: ClarityTokens.accent
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: itemData.title ? String(itemData.title) : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    font.weight: Font.Medium
                                    elide: Text.ElideRight
                                }

                                Rectangle {
                                    visible: Boolean(itemData.is_local_draft)
                                    radius: ClarityTokens.radius_capsule
                                    color: itemData.publish_state === "failed"
                                           ? ClarityTokens.surfaceRaised
                                           : ClarityTokens.surfaceSelected
                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: itemData.publish_state === "failed"
                                                  ? ClarityTokens.danger
                                                  : ClarityTokens.accent
                                    implicitHeight: 16
                                    implicitWidth: cwDraftTxt.implicitWidth + ClarityTokens.space_s8

                                    Text {
                                        id: cwDraftTxt
                                        anchors.centerIn: parent
                                        textFormat: Text.PlainText
                                        text: ClarityStrings.spacesDraftBadge
                                        color: itemData.publish_state === "failed"
                                               ? ClarityTokens.danger
                                               : ClarityTokens.accentText
                                        font.pixelSize: 10
                                        font.weight: Font.DemiBold
                                    }
                                }
                            }

                            Text {
                                visible: Boolean(itemData.space_title && String(itemData.space_title).trim().length > 0 &&
                                                 String(itemData.space_title).trim() !== String(itemData.title || "").trim())
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: itemData.space_title ? String(itemData.space_title) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                elide: Text.ElideRight
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.appController) root.appController.openContinueWorkingItem(itemData)
                    }
                }
            }

            Component {
                id: switcherPinnedComp
                Rectangle {
                    readonly property var entry: parent ? parent.entry : ({})
                    readonly property var itemData: (entry && entry.item) ? entry.item : ({})
                    readonly property string sid: itemData.id ? String(itemData.id) : ""
                    readonly property bool isCurrentSpace: sid.length > 0 && sid === root.activeLensId

                    objectName: "spacePinnedRow_" + sid
                    width: parent ? parent.width : 0
                    implicitHeight: pinRow.implicitHeight + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_r6
                    color: isCurrentSpace
                           ? ClarityTokens.surfaceSelected
                           : (pinHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                    HoverHandler { id: pinHover }

                    RowLayout {
                        id: pinRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityAvatar {
                            size: 28
                            monogram: itemData.avatar_monogram ? String(itemData.avatar_monogram) : "S"
                            colorIndex: itemData.avatar_color_index !== undefined ? itemData.avatar_color_index : 1
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: itemData.display_name ? String(itemData.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: Boolean(itemData.current_stage_name && String(itemData.current_stage_name).length > 0)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: itemData.current_stage_name ? String(itemData.current_stage_name) : ""
                                color: isCurrentSpace ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                elide: Text.ElideRight
                            }
                        }

                        // Pin icon shows STATE (filled/active pin — NEVER crossed-out unpin!)
                        ClarityButton {
                            objectName: "spacePinnedStateBtn_" + sid
                            variant: "icon"
                            implicitWidth: 26
                            implicitHeight: 26
                            active: true
                            iconSource: ClarityIcons.actionPin
                            accessibleLabel: ClarityStrings.spacesUnpin
                            ToolTip.visible: hovered
                            ToolTip.text: ClarityStrings.spacesUnpin
                            onClicked: if (root.appController && sid.length > 0) {
                                root.appController.pinSpace(sid, false)
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.rightMargin: 34
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.appController && sid.length > 0) {
                            root.appController.activateSpaceLens(sid)
                        }
                    }
                }
            }

            Component {
                id: switcherOtherComp
                Rectangle {
                    readonly property var entry: parent ? parent.entry : ({})
                    readonly property var itemData: (entry && entry.item) ? entry.item : ({})
                    readonly property string sid: itemData.id ? String(itemData.id) : ""
                    readonly property bool isCurrentSpace: sid.length > 0 && sid === root.activeLensId
                    readonly property string metaLine: {
                        const parts = []
                        if (itemData.parent_title && String(itemData.parent_title).length > 0) {
                            parts.push(String(itemData.parent_title))
                        }
                        if (itemData.current_stage_name && String(itemData.current_stage_name).length > 0) {
                            parts.push(String(itemData.current_stage_name))
                        }
                        if (itemData.member_count && Number(itemData.member_count) > 0) {
                            const mc = Number(itemData.member_count)
                            parts.push(mc === 1 ? ClarityStrings.spacesMembersOne
                                                : ClarityStrings.format(ClarityStrings.spacesMembersMany, { count: mc }))
                        }
                        return parts.join(" · ")
                    }

                    objectName: "spaceSwitcherRow_" + sid
                    width: parent ? parent.width : 0
                    implicitHeight: allRow.implicitHeight + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_r6
                    color: isCurrentSpace
                           ? ClarityTokens.surfaceSelected
                           : (allHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                    HoverHandler { id: allHover }

                    RowLayout {
                        id: allRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityAvatar {
                            size: 30
                            monogram: itemData.avatar_monogram ? String(itemData.avatar_monogram) : "S"
                            colorIndex: itemData.avatar_color_index !== undefined ? itemData.avatar_color_index : 1
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: itemData.display_name ? String(itemData.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: metaLine.length > 0
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: metaLine
                                color: isCurrentSpace ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                elide: Text.ElideRight
                            }
                        }

                        ClarityButton {
                            variant: "icon"
                            implicitWidth: 26
                            implicitHeight: 26
                            active: false
                            iconSource: ClarityIcons.actionPin
                            accessibleLabel: ClarityStrings.spacesPin
                            ToolTip.visible: hovered
                            ToolTip.text: ClarityStrings.spacesPin
                            onClicked: if (root.appController && sid.length > 0) {
                                root.appController.pinSpace(sid, true)
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.rightMargin: 34
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.appController && sid.length > 0) {
                            root.appController.activateSpaceLens(sid)
                        }
                    }
                }
            }

            Component {
                id: switcherEmptyComp
                Text {
                    width: parent ? parent.width : 0
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesEmptyList
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }
            }

            Component {
                id: switcherForumComp
                ColumnLayout {
                    readonly property var entry: parent ? parent.entry : ({})
                    readonly property int topPad: (entry && entry.topPad !== undefined) ? Number(entry.topPad) : 0
                    width: parent ? parent.width : 0
                    spacing: ClarityTokens.space_s4

                    Item {
                        visible: topPad > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(0, topPad - ClarityTokens.space_s4)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                        color: ClarityTokens.separator
                    }

                    Rectangle {
                        objectName: "spacesForumEntryRow"
                        Accessible.role: Accessible.Button
                        Accessible.name: ClarityStrings.spacesForumTitle
                        Layout.fillWidth: true
                        implicitHeight: forumEntryRow.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r6
                        color: forumEntryHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                        HoverHandler { id: forumEntryHover }

                        RowLayout {
                            id: forumEntryRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            ClarityIcon {
                                iconUrl: ClarityIcons.spacesDiscussion
                                size: 16
                                color: ClarityTokens.accentText
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: ClarityStrings.spacesForumTitle
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                            }

                            ClarityIcon {
                                iconUrl: ClarityIcons.actionChevronRight
                                size: 14
                                color: ClarityTokens.textSecondary
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.appController) root.appController.openPlatformForum()
                        }
                    }
                }
            }
        }

        // ---- MODE C: PLATFORM FORUM (Categories + Calm Working List) ----
        ColumnLayout {
            visible: root.isForumActive
            objectName: "spacesForumSidebar"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            Flickable {
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                clip: true
                contentWidth: forumCatRow.implicitWidth + ClarityTokens.space_s24
                contentHeight: height
                boundsBehavior: Flickable.StopAtBounds

                RowLayout {
                    id: forumCatRow
                    x: ClarityTokens.space_s12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: ClarityTokens.space_s4

                    Repeater {
                        model: root.forumCategories

                        ClarityPill {
                            required property var modelData
                            readonly property string cid: modelData && modelData.id ? String(modelData.id) : ""
                            objectName: "forumCategoryPill_" + cid
                            text: modelData && modelData.title ? String(modelData.title) : ""
                            selected: cid === root.activeForumCategoryId
                            onClicked: if (root.appController && cid.length > 0) {
                                root.appController.selectForumCategory(cid)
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

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: forumListCol.implicitHeight + ClarityTokens.space_s24
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: forumListCol
                    x: 0
                    y: ClarityTokens.space_s8
                    width: parent.width
                    spacing: ClarityTokens.space_s4

                    Repeater {
                        model: root.activeForumPosts

                        Item {
                            required property var modelData
                            readonly property string pid: modelData && modelData.id ? String(modelData.id) : ""
                            readonly property bool selected: Boolean(root.appController && root.appController.activePostId === pid)
                            Layout.fillWidth: true
                            implicitHeight: fRowRect.implicitHeight

                            Rectangle {
                                id: fRowRect
                                objectName: "forumPostRow_" + pid
                                Accessible.role: Accessible.ListItem
                                Accessible.name: modelData && modelData.title ? String(modelData.title) : ""
                                Accessible.selected: selected
                                x: ClarityTokens.space_s8
                                width: Math.max(0, parent.width - ClarityTokens.space_s16)
                                implicitHeight: fRowInner.implicitHeight + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_r10
                                color: selected ? ClarityTokens.surfaceSelected
                                                : (fHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                                HoverHandler { id: fHover }

                                ColumnLayout {
                                    id: fRowInner
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: ClarityTokens.space_s8
                                    spacing: 2

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData && modelData.title ? String(modelData.title) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: Boolean(modelData && modelData.author && modelData.author.display_name)
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: (modelData && modelData.author && modelData.author.display_name)
                                              ? String(modelData.author.display_name) : ""
                                        color: selected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.appController && pid.length > 0) {
                                        root.appController.selectSpacePost(pid)
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        objectName: "spacesForumEmptyText"
                        visible: root.activeForumPosts.length === 0
                        Layout.fillWidth: true
                        Layout.margins: ClarityTokens.space_s16
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesForumEmpty
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }
            }
        }

        // ---- MODE B: ACTIVE SPACE LENS (Scoped Working List + Review Mode) ----
        ColumnLayout {
            visible: !root.showSwitcher && !root.isForumActive
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Single-row Scope Chips Strip: `All · Posts · Docs · Updates` (NO `Needs you` chip, zero orphan wrap!)
            Rectangle {
                visible: !root.inReviewMode
                Layout.fillWidth: true
                Layout.preferredHeight: 42
                color: "transparent"

                RowLayout {
                    id: scopeChipsRow
                    objectName: "spacesScopeChipsRow"
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s4

                    ClarityPill {
                        objectName: "spaceScopeAll"
                        text: ClarityStrings.spacesScopeAll
                        selected: root.currentScope === "all"
                        onClicked: if (root.appController) root.appController.setSpaceScope("all")
                    }
                    ClarityPill {
                        objectName: "spaceScopePosts"
                        text: ClarityStrings.spacesScopePosts
                        selected: root.currentScope === "posts"
                        onClicked: if (root.appController) root.appController.setSpaceScope("posts")
                    }
                    ClarityPill {
                        objectName: "spaceScopeDocs"
                        text: ClarityStrings.spacesScopeDocs
                        selected: root.currentScope === "docs"
                        onClicked: if (root.appController) root.appController.setSpaceScope("docs")
                    }
                    ClarityPill {
                        objectName: "spaceScopeUpdates"
                        text: ClarityStrings.spacesScopeUpdates
                        selected: root.currentScope === "updates"
                        onClicked: if (root.appController) root.appController.setSpaceScope("updates")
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

            // Review Mode Header (`Review · <callout> · 2 / 3 ×`)
            Rectangle {
                visible: root.inReviewMode
                objectName: "spacesReviewModeBanner"
                Layout.fillWidth: true
                Layout.preferredHeight: 44
                color: ClarityTokens.surfaceSelected

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s8
                    spacing: ClarityTokens.space_s8

                    Text {
                        objectName: "spacesReviewHeaderText"
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        textFormat: Text.PlainText
                        text: {
                            const prefix = ClarityStrings.spacesReviewHeader.split("{title}")[0]
                            const title = root.activeCalloutTitle.length > 0 ? root.activeCalloutTitle : ClarityStrings.spacesResponses
                            return prefix + title
                        }
                        color: ClarityTokens.accentText
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    Text {
                        objectName: "spacesReviewCounterText"
                        textFormat: Text.PlainText
                        text: {
                            const total = root.responses.length
                            const cur = (total > 0 && root.appController && root.appController.activeResponseIndex >= 0)
                                        ? (root.appController.activeResponseIndex + 1) : 0
                            return "· " + cur + " / " + total
                        }
                        color: ClarityTokens.accentText
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                    }

                    ClarityButton {
                        objectName: "spacesExitReviewModeBtn"
                        variant: "icon"
                        implicitWidth: 28
                        implicitHeight: 28
                        iconSource: ClarityIcons.actionClose
                        accessibleLabel: ClarityStrings.inspectorClose
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.inspectorClose + " (Esc)"
                        onClicked: if (root.appController) root.appController.exitReviewMode()
                    }
                }
            }

            // Review Mode Response Queue
            ListView {
                visible: root.inReviewMode
                objectName: "spacesReviewQueueList"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s4
                model: root.responses
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                footer: Item {
                    visible: Boolean(root.appController && root.appController.postResponsesHasNextPage)
                    width: ListView.view ? ListView.view.width : 0
                    height: visible ? 44 : 0

                    ClarityButton {
                        objectName: "spacesLoadMoreResponsesBtn"
                        anchors.centerIn: parent
                        variant: "secondary"
                        implicitHeight: 30
                        text: ClarityStrings.feedLoadMore
                        onClicked: if (root.appController) root.appController.loadMorePostResponses()
                    }
                }

                delegate: Item {
                    required property var modelData
                    required property int index
                    readonly property string respId: modelData.id ? String(modelData.id) : ""
                    readonly property bool selected: root.appController && root.appController.activeResponseId === respId

                    width: ListView.view.width
                    height: respCard.implicitHeight

                    Rectangle {
                        id: respCard
                        x: ClarityTokens.space_s8
                        width: Math.max(0, parent.width - ClarityTokens.space_s16)
                        implicitHeight: respCol.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r10
                        color: selected ? ClarityTokens.surfaceSelected
                                        : (respHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                        HoverHandler { id: respHover }

                        ColumnLayout {
                            id: respCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s2

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: modelData.title ? String(modelData.title) : (ClarityStrings.spacesResponses + " " + (index + 1))
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: Boolean(modelData.author && modelData.author.display_name)
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: (modelData.author && modelData.author.display_name) ? String(modelData.author.display_name) : ""
                                color: selected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                elide: Text.ElideRight
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (root.appController) root.appController.selectSpaceResponse(respId)
                        }
                    }
                }
            }

            // Scoped Working List (`Needs you (n)` band above `This stage` selector header + authored order)
            Flickable {
                id: workingListFlick
                visible: !root.inReviewMode && root.currentScope !== "updates"
                objectName: "spacesWorkingList"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: workingListCol.implicitHeight + ClarityTokens.space_s24
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: workingListCol
                    x: 0
                    y: ClarityTokens.space_s8
                    width: workingListFlick.width
                    spacing: ClarityTokens.space_s4

                    // 0. Local Unfinished Drafts band (`WP-M7-2`: explicit Publish / Retry / Discard, NEVER auto-published!)
                    ColumnLayout {
                        visible: root.spaceDrafts.length > 0
                        objectName: "spacesDraftsBand"
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Text {
                            objectName: "spacesDraftsBandHeader"
                            Layout.leftMargin: ClarityTokens.space_s16
                            Layout.rightMargin: ClarityTokens.space_s16
                            textFormat: Text.PlainText
                            text: ClarityStrings.format(ClarityStrings.spacesDraftsSection, {
                                count: root.spaceDrafts.length
                            }).toUpperCase()
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.6
                        }

                        Repeater {
                            model: root.spaceDrafts

                            Item {
                                required property var modelData
                                readonly property string did: modelData && modelData.id ? String(modelData.id) : ""
                                readonly property bool failed: Boolean(modelData && modelData.publish_state === "failed")
                                readonly property bool publishing: Boolean(modelData && modelData.publish_state === "publishing")

                                Layout.fillWidth: true
                                implicitHeight: draftCard.implicitHeight

                                Rectangle {
                                    id: draftCard
                                    objectName: "spaceDraftRow_" + did
                                    x: ClarityTokens.space_s8
                                    width: Math.max(0, parent.width - ClarityTokens.space_s16)
                                    implicitHeight: draftCol.implicitHeight + ClarityTokens.space_s16
                                    radius: ClarityTokens.radius_r10
                                    color: draftHover.hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: failed ? ClarityTokens.danger : ClarityTokens.separator

                                    HoverHandler { id: draftHover }

                                    ColumnLayout {
                                        id: draftCol
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: ClarityTokens.space_s8
                                        spacing: ClarityTokens.space_s4

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s4

                                            Text {
                                                Layout.fillWidth: true
                                                textFormat: Text.PlainText
                                                text: (modelData && modelData.title && String(modelData.title).trim().length > 0)
                                                      ? String(modelData.title)
                                                      : ClarityStrings.spacesNewPost
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_secondary
                                                font.weight: Font.DemiBold
                                                elide: Text.ElideRight
                                            }

                                            Rectangle {
                                                radius: ClarityTokens.radius_capsule
                                                color: failed ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceSelected
                                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                                border.color: failed ? ClarityTokens.danger : ClarityTokens.accent
                                                implicitHeight: 16
                                                implicitWidth: dBadgeTxt.implicitWidth + ClarityTokens.space_s8

                                                Text {
                                                    id: dBadgeTxt
                                                    anchors.centerIn: parent
                                                    textFormat: Text.PlainText
                                                    text: publishing ? ClarityStrings.spacesDraftPublishing : ClarityStrings.spacesDraftBadge
                                                    color: failed ? ClarityTokens.danger : ClarityTokens.accentText
                                                    font.pixelSize: 10
                                                    font.weight: Font.DemiBold
                                                }
                                            }
                                        }

                                        RowLayout {
                                            visible: failed
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s4

                                            ClarityIcon {
                                                iconUrl: ClarityIcons.statusAlert
                                                size: 13
                                                color: ClarityTokens.danger
                                                Layout.alignment: Qt.AlignTop
                                                Layout.topMargin: 2
                                            }

                                            Text {
                                                objectName: "spaceDraftErrorText_" + did
                                                Layout.fillWidth: true
                                                textFormat: Text.PlainText
                                                text: (modelData && modelData.last_error && String(modelData.last_error).length > 0)
                                                      ? String(modelData.last_error)
                                                      : ClarityStrings.spacesDraftPublishFailed
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                wrapMode: Text.Wrap
                                                maximumLineCount: 2
                                                elide: Text.ElideRight
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s4

                                            ClarityButton {
                                                objectName: "spaceDraftPublishBtn_" + did
                                                variant: "secondary"
                                                active: true
                                                implicitHeight: 24
                                                enabled: !publishing
                                                text: failed ? ClarityStrings.spacesDraftRetryPublish : ClarityStrings.spacesDraftPublish
                                                onClicked: if (root.appController) root.appController.publishSavedDraft(did)
                                            }

                                            ClarityButton {
                                                objectName: "spaceDraftDiscardBtn_" + did
                                                variant: "secondary"
                                                implicitHeight: 24
                                                enabled: !publishing
                                                text: ClarityStrings.spacesDraftDiscard
                                                onClicked: if (root.appController) root.appController.discardPostDraft(did)
                                            }

                                            Item { Layout.fillWidth: true }
                                        }
                                    }

                                    MouseArea {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        height: draftCard.height - 32
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (root.appController) root.appController.openDraftInComposer(did)
                                    }
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.leftMargin: ClarityTokens.space_s12
                            Layout.rightMargin: ClarityTokens.space_s12
                            Layout.topMargin: ClarityTokens.space_s4
                            Layout.bottomMargin: ClarityTokens.space_s4
                            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }
                    }

                    // 1. Deduplicated `Needs you (n)` band (up to 3 rows + `+N more`, omitted when 0!)
                    ColumnLayout {
                        visible: root.needsYouItems.length > 0
                        objectName: "spacesNeedsYouBand"
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Text {
                            objectName: "spacesNeedsYouBandHeader"
                            Layout.leftMargin: ClarityTokens.space_s16
                            Layout.rightMargin: ClarityTokens.space_s16
                            textFormat: Text.PlainText
                            text: ClarityStrings.format(ClarityStrings.spacesNeedsYouBand, {
                                count: root.needsYouItems.length
                            }).toUpperCase()
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.6
                        }

                        Repeater {
                            model: root.needsYouExpanded
                                   ? root.needsYouItems
                                   : root.needsYouItems.slice(0, 3)

                            Item {
                                required property var modelData
                                readonly property string pid: modelData.id ? String(modelData.id) : ""
                                readonly property bool selected: root.appController && root.appController.activePostId === pid
                                readonly property int newCnt: Number(modelData.needs_you_new_count || 0)

                                Layout.fillWidth: true
                                implicitHeight: nyCard.implicitHeight

                                Rectangle {
                                    id: nyCard
                                    objectName: "spaceNeedsYouRow_" + pid
                                    Accessible.role: Accessible.ListItem
                                    Accessible.name: modelData.title ? String(modelData.title) : ""
                                    Accessible.selected: selected
                                    x: ClarityTokens.space_s8
                                    width: Math.max(0, parent.width - ClarityTokens.space_s16)
                                    implicitHeight: nyRow.implicitHeight + ClarityTokens.space_s16
                                    radius: ClarityTokens.radius_r10
                                    color: selected ? ClarityTokens.surfaceSelected
                                                    : (nyHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                                    HoverHandler { id: nyHover }

                                    RowLayout {
                                        id: nyRow
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: ClarityTokens.space_s8
                                        spacing: ClarityTokens.space_s8

                                        ClarityIcon {
                                            Layout.alignment: Qt.AlignTop
                                            Layout.topMargin: 2
                                            iconUrl: root.iconForPost(modelData)
                                            size: 16
                                            color: selected ? ClarityTokens.accentText : ClarityTokens.accent
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 4

                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 0
                                                    textFormat: Text.PlainText
                                                    text: modelData.title ? String(modelData.title) : ""
                                                    color: ClarityTokens.textPrimary
                                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                                    font.weight: Font.DemiBold
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    objectName: "spaceNeedsYouCount_" + pid
                                                    visible: newCnt > 0
                                                    textFormat: Text.PlainText
                                                    text: ClarityStrings.format(ClarityStrings.activityGroupNewCount, {
                                                        title: "", count: newCnt
                                                    }).replace(/^\s*·\s*/, "").trim()
                                                    color: selected ? ClarityTokens.accentText : ClarityTokens.accent
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                    font.weight: Font.DemiBold
                                                }
                                            }

                                            Text {
                                                objectName: "spaceNeedsYouSub_" + pid
                                                readonly property string subTxt: modelData.needs_you_is_open_poll
                                                      ? root.pollChoicesHintForPost(modelData)
                                                      : (modelData.needs_you_excerpt ? String(modelData.needs_you_excerpt) : "")
                                                visible: subTxt.length > 0
                                                Layout.fillWidth: true
                                                textFormat: Text.PlainText
                                                text: subTxt
                                                color: selected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (root.appController) root.appController.selectSpacePost(pid)
                                    }
                                }
                            }
                        }

                        // `+N more` reveal button when > 3 Needs you items
                        Rectangle {
                            visible: !root.needsYouExpanded && root.needsYouItems.length > 3
                            objectName: "spacesNeedsYouMoreBtn"
                            Accessible.role: Accessible.Button
                            Accessible.name: ClarityStrings.format(ClarityStrings.spacesNeedsYouMore, {
                                count: Math.max(0, root.needsYouItems.length - 3)
                            })
                            Layout.fillWidth: true
                            Layout.leftMargin: ClarityTokens.space_s12
                            Layout.rightMargin: ClarityTokens.space_s12
                            implicitHeight: 26
                            radius: ClarityTokens.radius_r6
                            color: nyMoreHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                            HoverHandler { id: nyMoreHover }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.leftMargin: ClarityTokens.space_s4
                                textFormat: Text.PlainText
                                text: ClarityStrings.format(ClarityStrings.spacesNeedsYouMore, {
                                    count: root.needsYouItems.length - 3
                                })
                                color: ClarityTokens.accent
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.Medium
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.needsYouExpanded = true
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.leftMargin: ClarityTokens.space_s16
                            Layout.rightMargin: ClarityTokens.space_s16
                            Layout.topMargin: ClarityTokens.space_s4
                            Layout.bottomMargin: ClarityTokens.space_s4
                            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }
                    }

                    // 2. `This stage` header IS the Stage Selector Dropdown (skips `is_hidden` stages!)
                    Rectangle {
                        id: stageHeaderBtn
                        objectName: "spaceStageDropdownBtn"
                        visible: root.visibleStages.length > 0
                        Layout.fillWidth: true
                        Layout.leftMargin: ClarityTokens.space_s8
                        Layout.rightMargin: ClarityTokens.space_s8
                        implicitHeight: 30
                        radius: ClarityTokens.radius_r6
                        color: stageHeaderHover.hovered ? ClarityTokens.surfaceHover : "transparent"

                        HoverHandler { id: stageHeaderHover }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s8
                            anchors.rightMargin: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s4

                            Text {
                                objectName: "spaceStageDropdownLabel"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: root.stageHeaderLabel.toUpperCase()
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                                font.letterSpacing: 0.6
                                elide: Text.ElideRight
                            }

                            ClarityIcon {
                                iconUrl: ClarityIcons.actionChevronDown
                                size: 13
                                color: ClarityTokens.textSecondary
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: stageSelectorMenu.popup(0, stageHeaderBtn.height + 2)
                        }

                        Menu {
                            id: stageSelectorMenu
                            width: stageHeaderBtn.width

                            MenuItem {
                                text: (root.activeStageId.length === 0 ? "✓ " : "    ") + ClarityStrings.spacesAllStages
                                onTriggered: if (root.appController) root.appController.setSpaceStageId("")
                            }

                            Repeater {
                                model: root.visibleStages

                                MenuItem {
                                    required property var modelData
                                    readonly property string sid: modelData.id ? String(modelData.id) : ""
                                    text: (root.activeStageId === sid ? "✓ " : "    ") +
                                          (modelData.name ? String(modelData.name) : "") +
                                          (modelData.is_current ? (" · " + ClarityStrings.spacesCurrentStage) : "")
                                    onTriggered: if (root.appController) root.appController.setSpaceStageId(sid)
                                }
                            }
                        }
                    }

                    // 3. Working List rows in authored order (`All stages` groups under authored stage headings!)
                    Repeater {
                        model: root.groupedWorkingEntries

                        Item {
                            required property var modelData
                            readonly property string entryType: modelData && modelData.entryType ? String(modelData.entryType) : "post"
                            readonly property var postObj: (entryType === "post" && modelData.post) ? modelData.post : ({})
                            readonly property string pid: postObj.id ? String(postObj.id) : ""
                            readonly property bool selected: entryType === "post" && root.appController && root.appController.activePostId === pid
                            readonly property string subMeta: entryType === "post" ? root.subMetaForPost(postObj, false) : ""

                            Layout.fillWidth: true
                            implicitHeight: entryType === "stage_header" ? 26 : postRowCard.implicitHeight

                            Text {
                                visible: entryType === "stage_header"
                                objectName: "spaceAllStagesGroupHeader_" + (modelData && modelData.stageId ? String(modelData.stageId) : "")
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: ClarityTokens.space_s16
                                anchors.rightMargin: ClarityTokens.space_s16
                                textFormat: Text.PlainText
                                text: modelData && modelData.stageName ? String(modelData.stageName) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                id: postRowCard
                                visible: entryType === "post"
                                objectName: "spacePostRow_" + pid
                                Accessible.role: Accessible.ListItem
                                Accessible.name: postObj.title ? String(postObj.title) : ""
                                Accessible.selected: selected
                                x: ClarityTokens.space_s8
                                width: Math.max(0, parent.width - ClarityTokens.space_s16)
                                implicitHeight: postRowLayout.implicitHeight + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_r10
                                color: selected ? ClarityTokens.surfaceSelected
                                                : (postHover.hovered ? ClarityTokens.surfaceHover : "transparent")

                                HoverHandler { id: postHover }

                                RowLayout {
                                    id: postRowLayout
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: ClarityTokens.space_s8
                                    spacing: ClarityTokens.space_s8

                                    ClarityIcon {
                                        Layout.alignment: Qt.AlignTop
                                        Layout.topMargin: 2
                                        iconUrl: root.iconForPost(postObj)
                                        size: 16
                                        color: selected
                                               ? ClarityTokens.accentText
                                               : ClarityTokens.textSecondary
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            Layout.fillWidth: true
                                            textFormat: Text.PlainText
                                            text: postObj.title ? String(postObj.title) : ""
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_secondary
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            objectName: "spacePostRowMeta_" + pid
                                            visible: subMeta.length > 0
                                            Layout.fillWidth: true
                                            textFormat: Text.PlainText
                                            text: subMeta
                                            color: selected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            elide: Text.ElideRight
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.appController) root.appController.selectSpacePost(pid)
                                }
                            }
                        }
                    }

                    Item {
                        visible: Boolean(root.appController && root.appController.spacePostsHasNextPage)
                        Layout.fillWidth: true
                        implicitHeight: 44

                        ClarityButton {
                            objectName: "spacesLoadMorePostsBtn"
                            anchors.centerIn: parent
                            variant: "secondary"
                            implicitHeight: 30
                            text: ClarityStrings.feedLoadMore
                            onClicked: if (root.appController) root.appController.loadMoreSpacePosts()
                        }
                    }
                }

                Text {
                    visible: root.needsYouItems.length === 0 && root.workingPosts.length === 0 && root.spaceDrafts.length === 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: workingListCol.y + workingListCol.implicitHeight + ClarityTokens.space_s24
                    width: Math.min(220, parent.width - ClarityTokens.space_s32)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesEmptyList
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }
            }

            // Updates info caption inside sidebar when Updates scope is active
            Item {
                visible: !root.inReviewMode && root.currentScope === "updates"
                Layout.fillWidth: true
                Layout.fillHeight: true

                ColumnLayout {
                    anchors.centerIn: parent
                    width: Math.min(240, parent.width - ClarityTokens.space_s32)
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        Layout.alignment: Qt.AlignHCenter
                        iconUrl: ClarityIcons.spacesDiscussion
                        size: 24
                        color: ClarityTokens.accent
                    }

                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesScopeUpdates
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: Font.DemiBold
                    }

                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                        text: (root.appController && root.appController.spaceUpdatesConnected)
                              ? root.activeSpaceName
                              : ClarityStrings.spacesUpdatesConnecting
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                    }
                }
            }
        }
    }
}
