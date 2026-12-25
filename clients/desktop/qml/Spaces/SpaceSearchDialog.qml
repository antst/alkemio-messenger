import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// WP-M7-2: Server-Backed Scoped Search Dialog (`Query.search` via `search_alkemio_json`)
// - Defaults to current Space scope when opened inside a Space Lens, with Space / Stage / All Alkemio selector
// - Optional category filter (`SPACES`, `COLLABORATION_TOOLS`, `FRAMINGS`, `CONTRIBUTIONS`, `CONTRIBUTORS`)
// - Cursor pagination (`Load more`) and direct in-app routing on hit click
Rectangle {
    id: root
    objectName: "spaceSearchOverlay"

    property var appController: null
    readonly property bool open: Boolean(appController && appController.spaceSearchOpen)
    readonly property string activeSpaceName: (appController && appController.activeSpaceDetail && appController.activeSpaceDetail.summary && appController.activeSpaceDetail.summary.display_name)
                                              ? String(appController.activeSpaceDetail.summary.display_name) : ""
    readonly property bool hasActiveSpace: Boolean(appController && appController.activeSpaceLensId && String(appController.activeSpaceLensId).length > 0)
    readonly property bool hasActiveStage: Boolean(appController && appController.activeSpaceStageId && String(appController.activeSpaceStageId).length > 0)
    readonly property string scope: (appController && appController.spaceSearchScope) ? String(appController.spaceSearchScope) : "all"
    readonly property string category: (appController && appController.spaceSearchCategory) ? String(appController.spaceSearchCategory) : ""
    readonly property var buckets: (appController && appController.spaceSearchBuckets) ? appController.spaceSearchBuckets : []
    readonly property bool loading: Boolean(appController && appController.spaceSearchLoading)
    readonly property bool hasMore: Boolean(appController && appController.spaceSearchHasMore)
    readonly property bool hasSearched: Boolean(appController && appController.spaceSearchHasSearched)
    readonly property string errorText: (appController && appController.spaceSearchError) ? String(appController.spaceSearchError) : ""

    visible: open
    anchors.fill: parent
    z: 62
    color: Qt.rgba(0, 0, 0, ClarityTokens.isDark ? 0.56 : 0.36)

    readonly property var categoryChips: [
        { key: "",                    label: ClarityStrings.spacesScopeAll },
        { key: "CONTRIBUTIONS",       label: ClarityStrings.spacesScopePosts },
        { key: "COLLABORATION_TOOLS", label: ClarityStrings.spacesScopeDocs },
        { key: "SPACES",              label: ClarityStrings.navSpaces },
        { key: "FRAMINGS",            label: ClarityStrings.spacesStages },
        { key: "CONTRIBUTORS",        label: ClarityStrings.spacesMembers }
    ]

    function categoryHeading(cat) {
        if (cat === "CONTRIBUTIONS") return ClarityStrings.spacesScopePosts
        if (cat === "COLLABORATION_TOOLS") return ClarityStrings.spacesScopeDocs
        if (cat === "SPACES") return ClarityStrings.navSpaces
        if (cat === "FRAMINGS") return ClarityStrings.spacesStages
        if (cat === "CONTRIBUTORS") return ClarityStrings.spacesMembers
        return cat
    }

    function iconForHit(hit) {
        const et = hit && hit.entity_type ? String(hit.entity_type).toLowerCase() : ""
        if (et === "space" || et === "subspace") return ClarityIcons.navSpaces
        if (et === "whiteboard") return ClarityIcons.docWhiteboard
        if (et === "memo") return ClarityIcons.docMemo
        if (et === "collabora_document") {
            const dk = hit && hit.document_kind ? String(hit.document_kind) : ""
            if (dk === "office_sheet") return ClarityIcons.docOfficeSheet
            if (dk === "office_slides") return ClarityIcons.docOfficeSlides
            if (dk === "office_drawing") return ClarityIcons.docOfficeDrawing
            return ClarityIcons.docOfficeText
        }
        if (et === "user" || et === "organization") return ClarityIcons.peopleUser
        return ClarityIcons.spacesDiscussion
    }

    function executeSearch(nextScope, nextCat, loadMore) {
        if (!root.appController) return
        root.appController.runSpaceSearch(
            searchInput.text,
            nextScope !== undefined ? nextScope : root.scope,
            nextCat !== undefined ? nextCat : root.category,
            Boolean(loadMore))
    }

    // Blocker #4: Only seed the search input ONCE when opening — NEVER overwrite user typing
    // or trailing spaces on `spaceSearchChanged` / debounce / result arrival!
    onOpenChanged: {
        if (open) {
            searchInput.text = (root.appController && root.appController.spaceSearchQuery)
                               ? String(root.appController.spaceSearchQuery) : ""
            Qt.callLater(function() { searchInput.forceActiveFocus() })
        } else {
            searchDebounce.stop()
        }
    }

    Timer {
        id: searchDebounce
        interval: 260
        repeat: false
        onTriggered: root.executeSearch(root.scope, root.category, false)
    }

    MouseArea {
        anchors.fill: parent
        onClicked: if (root.appController) root.appController.closeSpaceSearch()
    }

    Keys.onEscapePressed: if (root.appController) root.appController.closeSpaceSearch()

    Rectangle {
        id: searchCard
        objectName: "spaceSearchCard"
        anchors.centerIn: parent
        width: Math.min(660, Math.max(440, root.width - 80))
        height: Math.min(620, root.height - 64)
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.surfaceCanvas
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        MouseArea { anchors.fill: parent }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: ClarityTokens.space_s16
            spacing: ClarityTokens.space_s8

            // Top search bar
            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 38
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: searchInput.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                    border.color: searchInput.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            iconUrl: ClarityIcons.actionSearch
                            size: 16
                            color: ClarityTokens.textSecondary
                        }

                        TextInput {
                            id: searchInput
                            objectName: "spaceSearchInput"
                            Layout.fillWidth: true
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_body
                            selectByMouse: true
                            onTextEdited: searchDebounce.restart()
                            onAccepted: {
                                searchDebounce.stop()
                                root.executeSearch(root.scope, root.category, false)
                            }

                            Text {
                                visible: searchInput.text.length === 0
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                textFormat: Text.PlainText
                                text: (root.scope !== "all" && root.activeSpaceName.length > 0)
                                      ? ClarityStrings.format(ClarityStrings.spacesSearchPlaceholder, { space: root.activeSpaceName })
                                      : ClarityStrings.spacesSearchAllPlaceholder
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                ClarityButton {
                    objectName: "spaceSearchCloseBtn"
                    variant: "icon"
                    implicitWidth: 32
                    implicitHeight: 32
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.closeSpaceSearch()
                }
            }

            // Scope selector row (`This Space` / `This stage` / `All Alkemio`)
            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: {
                        const out = []
                        if (root.hasActiveSpace) {
                            out.push({ key: "space", label: root.activeSpaceName.length > 0 ? root.activeSpaceName : ClarityStrings.navSpaces })
                        }
                        if (root.hasActiveSpace && root.hasActiveStage) {
                            out.push({ key: "stage", label: ClarityStrings.spacesThisStage })
                        }
                        out.push({ key: "all", label: ClarityStrings.spacesAllMySpaces })
                        return out
                    }

                    Rectangle {
                        required property var modelData
                        readonly property bool active: root.scope === modelData.key
                        objectName: "spaceSearchScope_" + modelData.key
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: modelData.label
                        Accessible.checked: active
                        implicitHeight: 26
                        implicitWidth: scopeLbl.implicitWidth + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_capsule
                        color: active ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceRaised
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: active ? ClarityTokens.accent : ClarityTokens.separator

                        Text {
                            id: scopeLbl
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: modelData.label
                            color: active ? ClarityTokens.accentText : ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: active ? Font.DemiBold : Font.Medium
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.executeSearch(modelData.key, root.category, false)
                        }
                    }
                }

                Item { Layout.fillWidth: true }
            }

            // Category filter chips
            Flow {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: root.categoryChips

                    Rectangle {
                        required property var modelData
                        readonly property bool active: root.category === modelData.key
                        objectName: "spaceSearchCategory_" + (modelData.key.length > 0 ? modelData.key : "ALL")
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: modelData.label
                        Accessible.checked: active
                        implicitHeight: 24
                        implicitWidth: catLbl.implicitWidth + ClarityTokens.space_s12
                        radius: ClarityTokens.radius_capsule
                        color: active ? ClarityTokens.surfaceSelected : "transparent"
                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                        border.color: active ? ClarityTokens.accent : ClarityTokens.separator

                        Text {
                            id: catLbl
                            anchors.centerIn: parent
                            textFormat: Text.PlainText
                            text: modelData.label
                            color: active ? ClarityTokens.accentText : ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: active ? Font.DemiBold : Font.Normal
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.executeSearch(root.scope, modelData.key, false)
                        }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            // Results list
            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: resultsCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: resultsCol
                    width: parent.width
                    spacing: ClarityTokens.space_s12

                    Repeater {
                        model: root.buckets

                        ColumnLayout {
                            required property var modelData
                            readonly property var hits: (modelData && modelData.hits) ? modelData.hits : []
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            Text {
                                objectName: "spaceSearchBucketHeader_" + (modelData.category ? String(modelData.category) : "")
                                textFormat: Text.PlainText
                                text: root.categoryHeading(modelData.category ? String(modelData.category) : "").toUpperCase()
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                                font.letterSpacing: 0.6
                            }

                            Repeater {
                                model: hits

                                Rectangle {
                                    required property var modelData
                                    objectName: "spaceSearchHit_" + (modelData.id ? String(modelData.id) : "")
                                    Accessible.role: Accessible.ListItem
                                    Accessible.name: modelData.title ? String(modelData.title) : ""
                                    Layout.fillWidth: true
                                    implicitHeight: hitRow.implicitHeight + ClarityTokens.space_s16
                                    radius: ClarityTokens.radius_r10
                                    color: hitHover.hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: ClarityTokens.separator

                                    HoverHandler { id: hitHover }

                                    RowLayout {
                                        id: hitRow
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: ClarityTokens.space_s8
                                        spacing: ClarityTokens.space_s8

                                        ClarityIcon {
                                            Layout.alignment: Qt.AlignTop
                                            Layout.topMargin: 2
                                            iconUrl: root.iconForHit(modelData)
                                            size: 16
                                            color: ClarityTokens.accentText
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
                                                    text: modelData.title ? String(modelData.title) : ""
                                                    color: ClarityTokens.textPrimary
                                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                                    font.weight: Font.DemiBold
                                                    elide: Text.ElideRight
                                                }

                                                Text {
                                                    visible: Boolean(modelData.space_title && String(modelData.space_title).length > 0 &&
                                                                     String(modelData.space_title) !== String(modelData.title || ""))
                                                    textFormat: Text.PlainText
                                                    text: modelData.space_title ? String(modelData.space_title) : ""
                                                    color: ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }
                                            }

                                            Text {
                                                visible: Boolean(modelData.snippet && String(modelData.snippet).length > 0)
                                                Layout.fillWidth: true
                                                textFormat: Text.PlainText
                                                text: modelData.snippet ? String(modelData.snippet) : ""
                                                color: ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                elide: Text.ElideRight
                                                maximumLineCount: 2
                                                wrapMode: Text.Wrap
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (root.appController) root.appController.openSpaceSearchHit(modelData)
                                    }
                                }
                            }
                        }
                    }

                    // Load more cursor pagination
                    ClarityButton {
                        objectName: "spaceSearchLoadMoreBtn"
                        visible: root.hasMore && !root.loading
                        Layout.alignment: Qt.AlignHCenter
                        variant: "secondary"
                        implicitHeight: 30
                        text: ClarityStrings.feedLoadMore
                        onClicked: root.executeSearch(root.scope, root.category, true)
                    }

                    // Search error state (distinct from "No matching results")
                    Rectangle {
                        objectName: "spaceSearchErrorBanner"
                        visible: !root.loading && root.errorText.length > 0
                        Layout.fillWidth: true
                        implicitHeight: searchErrTxt.implicitHeight + ClarityTokens.space_s16
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: 1
                        border.color: ClarityTokens.danger

                        Text {
                            id: searchErrTxt
                            anchors.fill: parent
                            anchors.margins: ClarityTokens.space_s8
                            textFormat: Text.PlainText
                            text: root.errorText
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            wrapMode: Text.Wrap
                        }
                    }

                    // Loading state
                    Text {
                        objectName: "spaceSearchLoadingText"
                        visible: root.loading && root.buckets.length === 0
                        Layout.fillWidth: true
                        Layout.topMargin: ClarityTokens.space_s24
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: ClarityStrings.chatlistSearchPlaceholder + "…"
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }

                    // Empty state (ONLY after a search ran without error!)
                    Text {
                        objectName: "spaceSearchEmptyText"
                        visible: root.hasSearched && !root.loading && root.errorText.length === 0 && root.buckets.length === 0
                        Layout.fillWidth: true
                        Layout.topMargin: ClarityTokens.space_s24
                        horizontalAlignment: Text.AlignHCenter
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesSearchNoResults
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }
            }
        }
    }
}
