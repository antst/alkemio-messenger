import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Spaces Column 2 Sidebar (`ADR-0018`):
// - No active lens: Personal Switcher (`Continue working`, `Pinned`, `All my Spaces`) — ZERO Space homepage!
// - Active lens: Scoped Working List (`All | Needs you | Posts | Docs | Updates`, visible Stages selector,
//   typed Posts list, OR Review Mode Response queue).
Rectangle {
    id: root
    objectName: "spacesSidebarPane"

    property var appController: null

    readonly property string activeLensId: (appController && appController.activeSpaceLensId) ? appController.activeSpaceLensId : ""
    readonly property bool hasActiveLens: activeLensId.length > 0
    readonly property var detail: (appController && appController.activeSpaceDetail) ? appController.activeSpaceDetail : ({})
    readonly property var summary: (detail && detail.summary) ? detail.summary : ({})
    readonly property string activeSpaceName: summary.display_name ? String(summary.display_name) : ""
    readonly property bool activeSpacePinned: Boolean(summary.is_pinned_local)
    readonly property string currentScope: (appController && appController.spaceScope) ? appController.spaceScope : "all"
    readonly property string activeStageId: (appController && appController.activeSpaceStageId) ? appController.activeSpaceStageId : ""
    readonly property var visibleStages: (appController && appController.spaceVisibleStages) ? appController.spaceVisibleStages : []
    readonly property bool inReviewMode: Boolean(appController && appController.spaceReviewMode)
    readonly property var mySpaces: (appController && appController.mySpaces) ? appController.mySpaces : []
    readonly property var pinnedSpaces: (appController && appController.pinnedSpaces) ? appController.pinnedSpaces : []
    readonly property var continueWorking: (appController && appController.continueWorkingItems) ? appController.continueWorkingItems : []
    readonly property var posts: (appController && appController.spacePosts) ? appController.spacePosts : []
    readonly property var responses: (appController && appController.activePostResponses) ? appController.activePostResponses : []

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

    function scrollFlickHorizontal(flick, dx, dy) {
        const maxX = Math.max(0, flick.contentWidth - flick.width)
        if (maxX <= 0) return
        const raw = Math.abs(dy) > Math.abs(dx) ? dy : dx
        flick.contentX = Math.max(0, Math.min(maxX, flick.contentX - (raw / 120.0) * 64.0))
    }

    color: ClarityTokens.surfaceSidebar

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            // Switcher Header (no active lens)
            RowLayout {
                visible: !root.hasActiveLens
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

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
                    objectName: "spacesRefreshBtn"
                    variant: "icon"
                    iconSource: ClarityIcons.statusRefresh
                    accessibleLabel: ClarityStrings.timelineRetry
                    onClicked: if (root.appController) root.appController.refreshSpaces()
                }
            }

            // Active Space Lens Header (`<Space Name> ⌄` -> opens Outline + `All Spaces` clear button)
            RowLayout {
                visible: root.hasActiveLens
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s4

                ClarityButton {
                    objectName: "spacesClearLensBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    iconSource: ClarityIcons.actionChevronLeft
                    accessibleLabel: ClarityStrings.spacesClearLens
                    ToolTip.visible: hovered
                    ToolTip.text: ClarityStrings.spacesClearLens
                    onClicked: if (root.appController) root.appController.clearSpaceLens()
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
                        anchors.rightMargin: ClarityTokens.space_s8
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

                ClarityButton {
                    objectName: "spacesHeaderPinBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
                    active: root.activeSpacePinned
                    iconSource: root.activeSpacePinned ? ClarityIcons.actionUnpin : ClarityIcons.actionPin
                    accessibleLabel: root.activeSpacePinned ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin
                    ToolTip.visible: hovered
                    ToolTip.text: root.activeSpacePinned ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin
                    onClicked: if (root.appController) root.appController.pinSpace(root.activeLensId, !root.activeSpacePinned)
                }

                ClarityButton {
                    objectName: "spacesHeaderOutlineBtn"
                    variant: "icon"
                    implicitWidth: 30
                    implicitHeight: 30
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

        // ---- MODE A: PERSONAL SPACES SWITCHER (no active lens) ----
        Flickable {
            visible: !root.hasActiveLens
            objectName: "spacesSwitcherList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: switcherCol.implicitHeight + ClarityTokens.space_s24
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: switcherCol
                x: ClarityTokens.space_s12
                y: ClarityTokens.space_s12
                width: Math.max(0, parent.width - ClarityTokens.space_s24)
                spacing: ClarityTokens.space_s16

                // 1. Continue working
                ColumnLayout {
                    visible: root.continueWorking.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    Text {
                        objectName: "spacesSectionContinueWorking"
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesContinueWorking.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.continueWorking

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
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
                                    iconUrl: root.iconForContinueItem(modelData)
                                    size: 16
                                    color: ClarityTokens.accent
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.title ? String(modelData.title) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.Medium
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
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController) root.appController.openContinueWorkingItem(modelData)
                            }
                        }
                    }
                }

                // 2. Pinned Spaces (local only)
                ColumnLayout {
                    visible: root.pinnedSpaces.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    Text {
                        objectName: "spacesSectionPinned"
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesPinned.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.pinnedSpaces

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: pinRow.implicitHeight + ClarityTokens.space_s16
                            radius: ClarityTokens.radius_r6
                            color: pinHover.hovered ? ClarityTokens.surfaceHover : "transparent"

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
                                    monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "S"
                                    colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 1
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.display_name ? String(modelData.display_name) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: modelData.current_stage_name && String(modelData.current_stage_name).length > 0
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.current_stage_name ? String(modelData.current_stage_name) : ""
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }

                                ClarityButton {
                                    variant: "icon"
                                    implicitWidth: 26
                                    implicitHeight: 26
                                    iconSource: ClarityIcons.actionUnpin
                                    accessibleLabel: ClarityStrings.spacesUnpin
                                    onClicked: if (root.appController && modelData.id) {
                                        root.appController.pinSpace(String(modelData.id), false)
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                anchors.rightMargin: 34
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController && modelData.id) {
                                    root.appController.activateSpaceLens(String(modelData.id))
                                }
                            }
                        }
                    }
                }

                // 3. All my Spaces
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    Text {
                        objectName: "spacesSectionAllMySpaces"
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesAllMySpaces.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.mySpaces

                        Rectangle {
                            required property var modelData
                            readonly property bool isPinned: Boolean(modelData.is_pinned_local)
                            readonly property string metaLine: {
                                const parts = []
                                if (modelData.parent_title && String(modelData.parent_title).length > 0) {
                                    parts.push(String(modelData.parent_title))
                                }
                                if (modelData.current_stage_name && String(modelData.current_stage_name).length > 0) {
                                    parts.push(String(modelData.current_stage_name))
                                }
                                if (modelData.member_count && Number(modelData.member_count) > 0) {
                                    const mc = Number(modelData.member_count)
                                    parts.push(mc === 1 ? ClarityStrings.spacesMembersOne
                                                        : ClarityStrings.format(ClarityStrings.spacesMembersMany, { count: mc }))
                                }
                                return parts.join(" · ")
                            }

                            objectName: "spaceSwitcherRow_" + (modelData.id ? String(modelData.id) : "")
                            Layout.fillWidth: true
                            implicitHeight: allRow.implicitHeight + ClarityTokens.space_s16
                            radius: ClarityTokens.radius_r6
                            color: allHover.hovered ? ClarityTokens.surfaceHover : "transparent"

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
                                    monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "S"
                                    colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 1
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.display_name ? String(modelData.display_name) : ""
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
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        elide: Text.ElideRight
                                    }
                                }

                                ClarityButton {
                                    variant: "icon"
                                    implicitWidth: 26
                                    implicitHeight: 26
                                    active: isPinned
                                    iconSource: isPinned ? ClarityIcons.actionUnpin : ClarityIcons.actionPin
                                    accessibleLabel: isPinned ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin
                                    onClicked: if (root.appController && modelData.id) {
                                        root.appController.pinSpace(String(modelData.id), !isPinned)
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                anchors.rightMargin: 34
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController && modelData.id) {
                                    root.appController.activateSpaceLens(String(modelData.id))
                                }
                            }
                        }
                    }

                    Text {
                        visible: root.mySpaces.length === 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesEmptyList
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }
            }
        }

        // ---- MODE B: ACTIVE SPACE LENS (Scoped Working List + Review Mode) ----
        ColumnLayout {
            visible: root.hasActiveLens
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Scope Chips Strip: wrapping Flow so ALL 5 chips fit cleanly with ZERO mid-word clipping!
            Rectangle {
                visible: !root.inReviewMode
                Layout.fillWidth: true
                Layout.preferredHeight: scopeChipsFlow.implicitHeight + ClarityTokens.space_s16
                color: "transparent"

                Flow {
                    id: scopeChipsFlow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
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
                        objectName: "spaceScopeNeedsYou"
                        text: ClarityStrings.spacesScopeNeedsYou
                        selected: root.currentScope === "needs_you"
                        onClicked: if (root.appController) root.appController.setSpaceScope("needs_you")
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
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }
            }

            // Full-width Stage Selector Dropdown (skips `is_hidden` stages, ZERO mid-word clipping!)
            Item {
                visible: !root.inReviewMode && root.currentScope !== "updates" && root.visibleStages.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 42

                readonly property string activeStageDisplayText: {
                    if (!root.activeStageId || root.activeStageId.length === 0) {
                        return ClarityStrings.spacesAllStages
                    }
                    for (let i = 0; i < root.visibleStages.length; ++i) {
                        const st = root.visibleStages[i]
                        if (st && String(st.id) === root.activeStageId) {
                            const base = st.name ? String(st.name) : ClarityStrings.spacesAllStages
                            return st.is_current ? (base + " · " + ClarityStrings.spacesCurrentStage) : base
                        }
                    }
                    return ClarityStrings.spacesAllStages
                }

                Rectangle {
                    id: stageDropdownBtn
                    objectName: "spaceStageDropdownBtn"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s12
                    height: 30
                    radius: ClarityTokens.radius_r6
                    color: stageDropHover.hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: root.activeStageId.length > 0 ? ClarityTokens.accent : ClarityTokens.separator

                    HoverHandler { id: stageDropHover }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            iconUrl: ClarityIcons.spacesStage
                            size: 13
                            color: root.activeStageId.length > 0 ? ClarityTokens.accent : ClarityTokens.textSecondary
                        }

                        Text {
                            objectName: "spaceStageDropdownLabel"
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: parent.parent.parent.activeStageDisplayText
                            color: root.activeStageId.length > 0 ? ClarityTokens.accent : ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: Font.Medium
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
                        onClicked: stageSelectorMenu.popup(0, stageDropdownBtn.height + 2)
                    }

                    Menu {
                        id: stageSelectorMenu
                        width: stageDropdownBtn.width

                        MenuItem {
                            text: ClarityStrings.spacesAllStages
                            contentItem: Text {
                                textFormat: Text.PlainText
                                text: parent.text
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                            }
                            onTriggered: if (root.appController) root.appController.setSpaceStageId("")
                        }

                        Repeater {
                            model: root.visibleStages

                            MenuItem {
                                required property var modelData
                                readonly property string sid: modelData.id ? String(modelData.id) : ""
                                text: (modelData.name ? String(modelData.name) : "") +
                                      (modelData.is_current ? (" · " + ClarityStrings.spacesCurrentStage) : "")
                                contentItem: Text {
                                    textFormat: Text.PlainText
                                    text: parent.text
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    verticalAlignment: Text.AlignVCenter
                                    elide: Text.ElideRight
                                }
                                onTriggered: if (root.appController) root.appController.setSpaceStageId(sid)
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

            // Review Mode Header (when reviewing Callout responses)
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
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesReviewMode + " · " +
                              ((root.appController && root.appController.activeResponseIndex >= 0)
                               ? ((root.appController.activeResponseIndex + 1) + " / " + root.responses.length)
                               : String(root.responses.length))
                        color: ClarityTokens.accent
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }

                    ClarityButton {
                        objectName: "spacesExitReviewModeBtn"
                        variant: "icon"
                        implicitWidth: 28
                        implicitHeight: 28
                        iconSource: ClarityIcons.actionClose
                        accessibleLabel: ClarityStrings.inspectorClose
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
                        text: qsTr("Load more")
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
                                text: modelData.title ? String(modelData.title) : ("Response #" + (index + 1))
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: modelData.author && modelData.author.display_name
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

            // Scoped Working List (Posts / Docs / Needs you)
            ListView {
                visible: !root.inReviewMode && root.currentScope !== "updates"
                objectName: "spacesWorkingList"
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                topMargin: ClarityTokens.space_s8
                bottomMargin: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s4
                model: root.posts
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                footer: Item {
                    visible: Boolean(root.appController && root.appController.spacePostsHasNextPage)
                    width: ListView.view ? ListView.view.width : 0
                    height: visible ? 44 : 0

                    ClarityButton {
                        objectName: "spacesLoadMorePostsBtn"
                        anchors.centerIn: parent
                        variant: "secondary"
                        implicitHeight: 30
                        text: qsTr("Load more")
                        onClicked: if (root.appController) root.appController.loadMoreSpacePosts()
                    }
                }

                delegate: Item {
                    required property var modelData
                    readonly property string pid: modelData.id ? String(modelData.id) : ""
                    readonly property bool selected: root.appController && root.appController.activePostId === pid
                    readonly property string subMeta: {
                        const parts = []
                        if (modelData.stage_name && String(modelData.stage_name).length > 0) {
                            parts.push(String(modelData.stage_name))
                        }
                        if (modelData.response_count && Number(modelData.response_count) > 0) {
                            const rc = Number(modelData.response_count)
                            parts.push(rc === 1 ? ClarityStrings.spacesResponsesOne
                                                : ClarityStrings.format(ClarityStrings.spacesResponsesMany, { count: rc }))
                        }
                        if (modelData.content_kind === "poll" && modelData.poll && modelData.poll.total_votes !== undefined) {
                            const vc = Number(modelData.poll.total_votes)
                            parts.push(vc === 1 ? ClarityStrings.spacesPollVotesOne
                                                : ClarityStrings.format(ClarityStrings.spacesPollVotesMany, { count: vc }))
                        }
                        return parts.join(" · ")
                    }

                    width: ListView.view.width
                    height: postRowCard.implicitHeight

                    Rectangle {
                        id: postRowCard
                        objectName: "spacePostRow_" + pid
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
                                iconUrl: root.iconForPost(modelData)
                                size: 16
                                color: selected
                                       ? (ClarityTokens.dark ? "#5CE1F5" : "#085968")
                                       : ClarityTokens.textSecondary
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: modelData.title ? String(modelData.title) : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                }

                                Text {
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

                Text {
                    visible: parent.count === 0
                    anchors.centerIn: parent
                    width: Math.min(220, parent.width - ClarityTokens.space_s32)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    text: root.currentScope === "needs_you" ? ClarityStrings.spacesEmptyNeedsYou : ClarityStrings.spacesEmptyList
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
