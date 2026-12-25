import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Single Space Outline Sheet/Drawer (`docs/SPACES-UX-CONCEPT.md` §3.1 #5):
// Space structure FIRST (Description, Subspaces, Stages, Leads & Members),
// then Space actions BELOW structure (`Pin`/`Unpin`, `Join video meeting ↗` external Jitsi,
// `Open in browser ↗`, and Space DB links).
Rectangle {
    id: root
    objectName: "spaceOutlineDrawer"

    property var appController: null

    readonly property var detail: (appController && appController.activeSpaceDetail) ? appController.activeSpaceDetail : ({})
    readonly property var summary: (detail && detail.summary) ? detail.summary : ({})
    readonly property string spaceId: summary.id ? String(summary.id) : ""
    readonly property string spaceName: summary.display_name ? String(summary.display_name) : ""
    readonly property string descriptionText: detail.description ? String(detail.description) : (summary.tagline ? String(summary.tagline) : "")
    readonly property bool isPinned: Boolean(summary.is_pinned_local)
    readonly property string spaceUrl: summary.url ? String(summary.url) : ""
    readonly property string videoCallUrl: detail.video_call_url ? String(detail.video_call_url) : ""
    readonly property var visibleStages: (appController && appController.spaceVisibleStages) ? appController.spaceVisibleStages : []
    readonly property var subspaces: (detail && detail.subspaces) ? detail.subspaces : []
    readonly property var spaceLinks: (detail && detail.links) ? detail.links : []
    readonly property var leads: (detail && detail.leads) ? detail.leads : []
    readonly property var members: (appController && appController.spaceMembers) ? appController.spaceMembers : []
    // ui-qa #12: Deduplicate Leads out of the Members list so leads aren't listed twice!
    readonly property var nonLeadMembers: {
        const leadIds = ({})
        const leadNames = ({})
        for (let i = 0; i < leads.length; ++i) {
            const l = leads[i]
            if (l && l.id) leadIds[String(l.id)] = true
            if (l && l.display_name) leadNames[String(l.display_name).trim().toLowerCase()] = true
        }
        const out = []
        for (let j = 0; j < members.length; ++j) {
            const m = members[j]
            const a = (m && m.actor) ? m.actor : ({})
            const aid = a.id ? String(a.id) : ""
            const aname = a.display_name ? String(a.display_name).trim().toLowerCase() : ""
            if ((aid.length > 0 && leadIds[aid]) || (aname.length > 0 && leadNames[aname])) {
                continue
            }
            out.push(m)
        }
        return out
    }
    readonly property var membership: (detail && detail.membership) ? detail.membership : ({})
    readonly property string membershipStatus: (membership && membership.status) ? String(membership.status) : ""
    readonly property var canMap: (detail && detail.can) ? detail.can : ({})
    readonly property bool canJoinSpace: Boolean(canMap && canMap.join)
    readonly property bool canApplySpace: Boolean(canMap && canMap.apply && membershipStatus !== "member" && membershipStatus !== "applied" && membershipStatus !== "invited")
    readonly property bool isApplicationPending: membershipStatus === "applied"
    readonly property var wouldJoinList: (membership && membership.would_join) ? membership.would_join : []
    readonly property string wouldJoinNames: {
        const names = []
        for (let i = 0; i < wouldJoinList.length; ++i) {
            if (wouldJoinList[i] && wouldJoinList[i].display_name) {
                names.push(String(wouldJoinList[i].display_name))
            }
        }
        return names.join(", ")
    }

    color: ClarityTokens.surfaceCanvas

    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Clarity.hairline(Screen.devicePixelRatio)
        color: ClarityTokens.separator
        z: 10
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Clarity Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.spacesOutline
                    size: 16
                    color: ClarityTokens.accent
                }

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesOutline
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    elide: Text.ElideRight
                }

                ClarityButton {
                    objectName: "spaceOutlineCloseBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.closeSpaceOutline()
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

        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: width
            contentHeight: outlineCol.implicitHeight + ClarityTokens.space_s24 * 2
            boundsBehavior: Flickable.StopAtBounds

            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            ColumnLayout {
                id: outlineCol
                x: ClarityTokens.space_s16
                y: ClarityTokens.space_s16
                width: parent.width - ClarityTokens.space_s32
                spacing: ClarityTokens.space_s16

                // 1. Space Name + Description
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        objectName: "spaceOutlineSpaceName"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.spaceName
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        wrapMode: Text.Wrap
                    }

                    Text {
                        visible: root.descriptionText.length > 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.descriptionText
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        wrapMode: Text.Wrap
                        lineHeight: 1.4
                    }
                }

                // Join Space banner (non-member with `would_join` consequences)
                Rectangle {
                    visible: root.canJoinSpace
                    objectName: "spaceOutlineJoinCard"
                    Layout.fillWidth: true
                    implicitHeight: joinCol.implicitHeight + ClarityTokens.space_s20
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceSelected
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.accent

                    ColumnLayout {
                        id: joinCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: ClarityTokens.space_s12
                        spacing: ClarityTokens.space_s8

                        Text {
                            objectName: "spaceOutlineWouldJoinText"
                            visible: root.wouldJoinNames.length > 0
                            Layout.fillWidth: true
                            textFormat: Text.PlainText
                            text: ClarityStrings.format(ClarityStrings.spacesWouldJoinNotice, { spaces: root.wouldJoinNames })
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            wrapMode: Text.Wrap
                        }

                        ClarityButton {
                            objectName: "spaceOutlineJoinBtn"
                            variant: "primary"
                            implicitHeight: 34
                            text: ClarityStrings.spacesJoinSpace
                            iconSource: ClarityIcons.peopleUserPlus
                            onClicked: if (root.appController) root.appController.joinActiveSpace()
                        }
                    }
                }

                // 2. Subspaces (clicking switches lens!)
                ColumnLayout {
                    visible: root.subspaces.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesSubspaces.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.subspaces

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 44
                            radius: ClarityTokens.radius_r6
                            color: subHover.hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            HoverHandler { id: subHover }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: ClarityTokens.space_s12
                                anchors.rightMargin: ClarityTokens.space_s12
                                spacing: ClarityTokens.space_s8

                                ClarityAvatar {
                                    size: 24
                                    monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "S"
                                    colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 1
                                }

                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: modelData.display_name ? String(modelData.display_name) : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    font.weight: Font.Medium
                                    elide: Text.ElideRight
                                }

                                ClarityIcon {
                                    iconUrl: ClarityIcons.actionChevronRight
                                    size: 14
                                    color: ClarityTokens.textTertiary
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController && modelData.id) {
                                    root.appController.activateSpaceLens(String(modelData.id))
                                }
                            }
                        }
                    }
                }

                // 3. Authored Stages (skipping `is_hidden`)
                ColumnLayout {
                    visible: root.visibleStages.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesStages.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.visibleStages

                        Rectangle {
                            required property var modelData
                            readonly property string stageId: modelData.id ? String(modelData.id) : ""
                            readonly property bool isCurrent: Boolean(modelData.is_current)
                            readonly property bool isSelected: root.appController && root.appController.activeSpaceStageId === stageId

                            Layout.fillWidth: true
                            implicitHeight: stageRow.implicitHeight + ClarityTokens.space_s16
                            radius: ClarityTokens.radius_r6
                            color: isSelected ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: isSelected ? ClarityTokens.accent : ClarityTokens.separator

                            ColumnLayout {
                                id: stageRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: ClarityTokens.space_s8
                                spacing: ClarityTokens.space_s2

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: modelData.name ? String(modelData.name) : ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        visible: isCurrent
                                        radius: ClarityTokens.radius_capsule
                                        color: ClarityTokens.surfaceCanvas
                                        border.width: Clarity.hairline(Screen.devicePixelRatio)
                                        border.color: ClarityTokens.accent
                                        implicitHeight: 18
                                        implicitWidth: curTxt.implicitWidth + ClarityTokens.space_s12

                                        Text {
                                            id: curTxt
                                            anchors.centerIn: parent
                                            textFormat: Text.PlainText
                                            text: ClarityStrings.spacesCurrentStage
                                            color: ClarityTokens.accentText
                                            font.pixelSize: 10
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }

                                Text {
                                    visible: modelData.description && String(modelData.description).length > 0
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: modelData.description ? String(modelData.description) : ""
                                    color: isSelected ? ClarityTokens.textPrimary : ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    wrapMode: Text.Wrap
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.appController) {
                                    root.appController.setSpaceStageId(isSelected ? "" : stageId)
                                }
                            }
                        }
                    }
                }

                // 4. Leads
                ColumnLayout {
                    visible: root.leads.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesLeads.toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.leads

                        RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ClarityAvatar {
                                size: 26
                                mxcUri: modelData.avatar_mxc ? String(modelData.avatar_mxc) : ""
                                monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "?"
                                colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 0
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: modelData.display_name ? String(modelData.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                // 5. Members (deduplicated against Leads per ui-qa #12!)
                ColumnLayout {
                    visible: root.nonLeadMembers.length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        textFormat: Text.PlainText
                        text: (root.nonLeadMembers.length === 1
                               ? ClarityStrings.spacesMembersOne
                               : ClarityStrings.format(ClarityStrings.spacesMembersMany, { count: root.nonLeadMembers.length })).toUpperCase()
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.6
                    }

                    Repeater {
                        model: root.nonLeadMembers

                        RowLayout {
                            required property var modelData
                            readonly property var actor: modelData.actor ? modelData.actor : ({})
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ClarityAvatar {
                                size: 24
                                mxcUri: actor.avatar_mxc ? String(actor.avatar_mxc) : ""
                                monogram: actor.avatar_monogram ? String(actor.avatar_monogram) : "?"
                                colorIndex: actor.avatar_color_index !== undefined ? actor.avatar_color_index : 0
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: actor.display_name ? String(actor.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: modelData.roles && modelData.roles.length > 0
                                textFormat: Text.PlainText
                                text: (modelData.roles && modelData.roles.length > 0) ? String(modelData.roles[0]) : ""
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                            }
                        }
                    }

                    ClarityButton {
                        objectName: "spaceOutlineLoadMoreMembersBtn"
                        visible: Boolean(root.appController && root.appController.spaceMembersHasNextPage)
                        Layout.fillWidth: true
                        variant: "secondary"
                        implicitHeight: 32
                        text: ClarityStrings.feedLoadMore
                        onClicked: if (root.appController) root.appController.loadMoreSpaceMembers()
                    }
                }

                // 6. Space Actions BELOW Space structure (`Unpin`/`Pin`, `Join video meeting ↗`, `Open in browser ↗`, DB links)
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                ColumnLayout {
                    objectName: "spaceOutlineActionsSection"
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Flow {
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s8

                        ClarityButton {
                            objectName: "spaceOutlineApplyBtn"
                            visible: root.canApplySpace
                            variant: "primary"
                            implicitHeight: 32
                            iconSource: ClarityIcons.peopleUserPlus
                            text: ClarityStrings.spacesApplyToJoin
                            onClicked: if (root.appController && root.spaceId.length > 0) {
                                root.appController.openSpaceApplyDialog(root.spaceId)
                            }
                        }

                        Rectangle {
                            objectName: "spaceOutlineAppliedBadge"
                            visible: root.isApplicationPending
                            radius: ClarityTokens.radius_capsule
                            color: ClarityTokens.surfaceSelected
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.accent
                            implicitHeight: 32
                            implicitWidth: appliedBadgeTxt.implicitWidth + ClarityTokens.space_s24

                            Text {
                                id: appliedBadgeTxt
                                anchors.centerIn: parent
                                textFormat: Text.PlainText
                                text: ClarityStrings.spacesApplyPending
                                color: ClarityTokens.accentText
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                            }
                        }

                        ClarityButton {
                            objectName: "spaceOutlinePinBtn"
                            variant: "secondary"
                            active: root.isPinned
                            implicitHeight: 32
                            iconSource: ClarityIcons.actionPin
                            text: root.isPinned ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin
                            onClicked: if (root.appController && root.spaceId.length > 0) {
                                root.appController.pinSpace(root.spaceId, !root.isPinned)
                            }
                        }

                        // External Jitsi meeting link — explicitly external, NEVER disguised as LiveKit!
                        ClarityButton {
                            objectName: "spaceOutlineVideoMeetingBtn"
                            visible: root.videoCallUrl.length > 0
                            variant: "secondary"
                            implicitHeight: 32
                            iconSource: ClarityIcons.messageExternalLink
                            text: ClarityStrings.spacesJoinVideoMeeting + " ↗"
                            onClicked: if (root.appController) root.appController.openExternalUrl(root.videoCallUrl)
                        }

                        ClarityButton {
                            objectName: "spaceOutlineBrowserBtn"
                            visible: root.spaceUrl.length > 0
                            variant: "secondary"
                            implicitHeight: 32
                            iconSource: ClarityIcons.messageExternalLink
                            text: ClarityStrings.spacesOpenInBrowser + " ↗"
                            onClicked: if (root.appController) root.appController.openExternalUrl(root.spaceUrl)
                        }
                    }

                    // Space DB Links (`Space.links` -> unified `openLink(url)` router!)
                    ColumnLayout {
                        visible: root.spaceLinks.length > 0
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Repeater {
                            model: root.spaceLinks

                            ClarityButton {
                                required property var modelData
                                readonly property string linkUri: modelData.uri ? String(modelData.uri) : (modelData.url ? String(modelData.url) : "")
                                visible: linkUri.length > 0
                                Layout.fillWidth: true
                                variant: "secondary"
                                alignLeft: true
                                implicitHeight: 32
                                iconSource: ClarityIcons.messageLink
                                text: (modelData.title && String(modelData.title).length > 0) ? String(modelData.title) : linkUri
                                onClicked: if (root.appController) root.appController.openLink(linkUri)
                            }
                        }
                    }
                }
            }
        }
    }
}
