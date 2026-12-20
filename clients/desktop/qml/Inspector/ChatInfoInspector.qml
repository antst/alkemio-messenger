import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Distinct 1-on-1 "Contact Info" vs "Group Info" Clarity Inspector (ADR-0013 / WP-UI4).
// - Direct (`!selectedRoomIsGroup`): Contact Info, 72px avatar + live presence, @handle,
//   AI badge, inline Alkemio profile (tagline, bio, location, links, skill pills, View Full Profile…),
//   4-button Quick Action bar, Folders, Shared Media, Pin/Archive — ZERO Members/roles/Add/Leave.
// - Group (`selectedRoomIsGroup`): Group Info, 72px avatar, N people + topic, 4-button Quick Action bar,
//   Folders, Shared Media, People (N) with Admin/Moderator-only pills, Pin/Archive/Leave Group.
Rectangle {
    id: root

    property var appController: null
    signal openNewFolderRequested(string preselectedRoomId)
    signal searchInChatRequested()

    readonly property bool isGroup: appController ? appController.selectedRoomIsGroup : false
    readonly property bool isAi: appController ? appController.selectedRoomIsAi : false
    readonly property var profile: appController ? appController.selectedContactProfile : ({})
    readonly property var customFolders: (appController && appController.folders && typeof appController.folders.customFoldersList === "function")
                                         ? appController.folders.customFoldersList()
                                         : []
    readonly property var roomFolderIds: appController ? appController.selectedRoomFolderIds : []

    color: ClarityTokens.surfaceSidebar

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Inspector Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12

                Text {
                    objectName: "inspectorHeaderTitle"
                    Layout.fillWidth: true
                    text: {
                        if (root.appController && root.appController.inspectorMode === "search") {
                            return ClarityStrings.inspectorSearch
                        }
                        return root.isGroup
                               ? ClarityStrings.inspectorGroupInfo
                               : ClarityStrings.inspectorContactInfo
                    }
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                }

                ClarityButton {
                    variant: "icon"
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.inspectorMode = ""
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

        // Scrollable Inspector Body
        Flickable {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: width
            contentHeight: inspectorBodyCol.implicitHeight + ClarityTokens.space_s24
            clip: true

            ColumnLayout {
                id: inspectorBodyCol
                width: parent.width - ClarityTokens.space_s32
                x: ClarityTokens.space_s16
                y: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s16

                // Hero: 72 px avatar, title, @handle / people count, AI badge, presence
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    ClarityAvatar {
                        Layout.alignment: Qt.AlignHCenter
                        monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                        colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                        size: ClarityTokens.avatar_info
                        online: !root.isGroup && root.appController && root.appController.selectedRoomIsOnline
                        ringColor: ClarityTokens.surfaceSidebar
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        Text {
                            text: root.appController ? root.appController.selectedRoomTitle : ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_title
                            font.weight: ClarityTokens.fontWeight_title
                            elide: Text.ElideRight
                        }

                        // Virtual Contributor / AI badge
                        Rectangle {
                            visible: !root.isGroup && (root.isAi || (root.profile && root.profile.kind === "agent"))
                            radius: ClarityTokens.radius_r6
                            color: Qt.rgba(ClarityTokens.ai.r, ClarityTokens.ai.g, ClarityTokens.ai.b, 0.16)
                            implicitHeight: 20
                            implicitWidth: aiLbl.implicitWidth + ClarityTokens.space_s12

                            Text {
                                id: aiLbl
                                anchors.centerIn: parent
                                text: "AI"
                                color: ClarityTokens.ai
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: Font.DemiBold
                            }
                        }
                    }

                    // Subtitle: "@handle · Online" (1-on-1) or "4 people" (Group)
                    Text {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        text: {
                            if (root.isGroup) {
                                const n = root.appController ? root.appController.members.count : 0
                                return n > 0 ? ClarityStrings.format(ClarityStrings.headerPeopleCount, { count: n }) : ""
                            }
                            const handle = (root.profile && root.profile.handle) ? ("@" + root.profile.handle) : ""
                            const presence = root.appController ? root.appController.selectedRoomPresenceLabel : ""
                            if (handle.length > 0 && presence.length > 0) return handle + " · " + presence
                            return handle.length > 0 ? handle : presence
                        }
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                    }

                    // Group topic OR Contact tagline
                    Text {
                        visible: text.length > 0
                        Layout.fillWidth: true
                        Layout.topMargin: ClarityTokens.space_s4
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        text: root.isGroup
                              ? (root.appController ? root.appController.selectedRoomTopic : "")
                              : ((root.profile && root.profile.tagline) ? root.profile.tagline : "")
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                    }
                }

                // 4-Button Quick Action Bar (Call | Video | Mute/Unmute | Search or Add)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Repeater {
                        model: [
                            {
                                id: "call",
                                icon: ClarityIcons.callPhone,
                                label: ClarityStrings.profileCall,
                                enabled: !root.isAi
                            },
                            {
                                id: "video",
                                icon: ClarityIcons.callVideo,
                                label: "Video",
                                enabled: !root.isAi
                            },
                            {
                                id: "mute",
                                icon: (root.appController && root.appController.selectedRoomIsMuted)
                                      ? ClarityIcons.actionUnmute : ClarityIcons.actionMute,
                                label: (root.appController && root.appController.selectedRoomIsMuted)
                                       ? "Unmute" : "Mute",
                                enabled: true
                            },
                            {
                                id: root.isGroup ? "add" : "search",
                                icon: root.isGroup ? ClarityIcons.peopleUserPlus : ClarityIcons.actionSearch,
                                label: root.isGroup ? "Add" : ClarityStrings.inspectorSearch,
                                enabled: true
                            }
                        ]

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredHeight: 54
                            radius: ClarityTokens.radius_r10
                            color: qaArea.containsMouse && modelData.enabled
                                   ? ClarityTokens.surfaceHover
                                   : ClarityTokens.surfaceRaised
                            opacity: modelData.enabled ? 1.0 : 0.45

                            Column {
                                anchors.centerIn: parent
                                spacing: ClarityTokens.space_s4

                                ClarityIcon {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    iconUrl: modelData.icon
                                    size: 16
                                    color: ClarityTokens.accent
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.label
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }

                            MouseArea {
                                id: qaArea
                                anchors.fill: parent
                                enabled: modelData.enabled
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!root.appController) return
                                    if (modelData.id === "mute") {
                                        root.appController.toggleSelectedRoomMuted()
                                    } else if (modelData.id === "search") {
                                        root.searchInChatRequested()
                                    }
                                }
                            }
                        }
                    }
                }

                // -----------------------------------------------------------------
                // 1-ON-1 CONTACT PROFILE DETAILS (Bio, Location, Links, Skill Pills)
                // -----------------------------------------------------------------
                ColumnLayout {
                    objectName: "contactProfileSection"
                    visible: !root.isGroup && root.profile && Object.keys(root.profile).length > 0
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s12

                    Rectangle {
                        Layout.fillWidth: true
                        height: Clarity.hairline(Screen.devicePixelRatio)
                        color: ClarityTokens.separator
                    }

                    Text {
                        visible: Boolean(root.profile.description)
                        Layout.fillWidth: true
                        text: root.profile.description || ""
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        lineHeight: ClarityTokens.lineHeight_bodySmall
                        lineHeightMode: Text.FixedHeight
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        visible: Boolean(root.profile.locationDisplay)
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            iconUrl: ClarityIcons.navSpaces
                            size: 14
                            color: ClarityTokens.textTertiary
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.profile.locationDisplay || ""
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            elide: Text.ElideRight
                        }
                    }

                    // Clickable links
                    ColumnLayout {
                        visible: Boolean(root.profile && root.profile.links && root.profile.links.length > 0)
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Repeater {
                            model: root.profile.links || []

                            RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                ClarityIcon {
                                    iconUrl: ClarityIcons.messageExternalLink
                                    size: 13
                                    color: ClarityTokens.accent
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: modelData.title || modelData.uri || ""
                                    color: ClarityTokens.accent
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    elide: Text.ElideRight

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (root.appController) root.appController.openExternalUrl(modelData.uri)
                                    }
                                }
                            }
                        }
                    }

                    // Skill pills
                    Flow {
                        visible: Boolean(root.profile && root.profile.skills && root.profile.skills.length > 0)
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Repeater {
                            model: root.profile.skills || []

                            Rectangle {
                                required property string modelData
                                radius: ClarityTokens.radius_r6
                                color: ClarityTokens.surfaceRaised
                                implicitHeight: 24
                                implicitWidth: skillTxt.implicitWidth + ClarityTokens.space_s12

                                Text {
                                    id: skillTxt
                                    anchors.centerIn: parent
                                    text: modelData
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }
                        }
                    }

                    ClarityButton {
                        visible: Boolean(root.profile.website)
                        Layout.fillWidth: true
                        variant: "secondary"
                        implicitHeight: 32
                        iconSource: ClarityIcons.messageExternalLink
                        text: ClarityStrings.inspectorViewFullProfile
                        onClicked: if (root.appController) root.appController.openExternalUrl(root.profile.website)
                    }
                }

                // -----------------------------------------------------------------
                // CUSTOM FOLDERS SECTION (Both Contact Info & Group Info)
                // -----------------------------------------------------------------
                Rectangle {
                    Layout.fillWidth: true
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        text: ClarityStrings.inspectorFolders
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: ClarityTokens.fontWeight_caption
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        Repeater {
                            model: root.customFolders

                            ClarityPill {
                                required property var modelData
                                readonly property bool isMember: root.roomFolderIds.indexOf(modelData.folderId) >= 0
                                emoji: modelData.iconEmoji || ""
                                text: modelData.title || ""
                                selected: isMember
                                onClicked: {
                                    if (root.appController) {
                                        root.appController.toggleRoomInFolder(
                                            modelData.folderId,
                                            root.appController.selectedRoomId,
                                            !isMember)
                                    }
                                }
                            }
                        }

                        ClarityPill {
                            text: "+ " + ClarityStrings.foldersNewFolder
                            onClicked: root.openNewFolderRequested(root.appController ? root.appController.selectedRoomId : "")
                        }
                    }
                }

                // -----------------------------------------------------------------
                // SHARED MEDIA SHORTCUT (Both Contact Info & Group Info)
                // -----------------------------------------------------------------
                Rectangle {
                    Layout.fillWidth: true
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        text: ClarityStrings.inspectorShared
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: ClarityTokens.fontWeight_caption
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        ClarityPill { text: ClarityStrings.inspectorSharedMedia; selected: true }
                        ClarityPill { text: ClarityStrings.inspectorSharedFiles }
                        ClarityPill { text: ClarityStrings.inspectorSharedLinks }
                    }
                }

                // -----------------------------------------------------------------
                // GROUP-ONLY PEOPLE LIST (NEVER shown in 1-on-1 Contact Info!)
                // -----------------------------------------------------------------
                ColumnLayout {
                    objectName: "groupMembersSection"
                    visible: root.isGroup
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Rectangle {
                        Layout.fillWidth: true
                        height: Clarity.hairline(Screen.devicePixelRatio)
                        color: ClarityTokens.separator
                    }

                    Text {
                        text: ClarityStrings.format(ClarityStrings.inspectorPeopleCount, {
                            count: root.appController ? root.appController.members.count : 0
                        })
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: ClarityTokens.fontWeight_caption
                    }

                    Repeater {
                        model: root.appController ? root.appController.members : null

                        Item {
                            required property string displayName
                            required property string avatarMonogram
                            required property int avatarColorIndex
                            required property string roleLabel
                            required property bool isOnline

                            Layout.fillWidth: true
                            Layout.preferredHeight: 40

                            RowLayout {
                                anchors.fill: parent
                                spacing: ClarityTokens.space_s8

                                ClarityAvatar {
                                    monogram: avatarMonogram
                                    colorIndex: avatarColorIndex
                                    size: ClarityTokens.avatar_compact
                                    online: isOnline
                                    ringColor: ClarityTokens.surfaceSidebar
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: displayName
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    elide: Text.ElideRight
                                }

                                // Show ONLY Admin / Moderator badges (never noisy "Member")
                                Rectangle {
                                    visible: roleLabel === "Admin" || roleLabel === "Moderator"
                                    radius: ClarityTokens.radius_r6
                                    color: ClarityTokens.surfaceSelected
                                    implicitHeight: 20
                                    implicitWidth: roleBadgeTxt.implicitWidth + ClarityTokens.space_s8

                                    Text {
                                        id: roleBadgeTxt
                                        anchors.centerIn: parent
                                        text: roleLabel
                                        color: ClarityTokens.accent
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.weight: Font.Medium
                                    }
                                }
                            }
                        }
                    }
                }

                // -----------------------------------------------------------------
                // FOOTER ACTIONS (Pin / Archive, plus Group-only red Leave Group)
                // -----------------------------------------------------------------
                Rectangle {
                    Layout.fillWidth: true
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s4

                    ClarityButton {
                        Layout.fillWidth: true
                        variant: "ghost"
                        implicitHeight: 34
                        iconSource: (root.appController && root.appController.selectedRoomIsPinned)
                                    ? ClarityIcons.actionUnpin : ClarityIcons.actionPin
                        text: (root.appController && root.appController.selectedRoomIsPinned)
                              ? ClarityStrings.inspectorUnpinChat : ClarityStrings.inspectorPinChat
                        onClicked: if (root.appController) root.appController.toggleSelectedRoomPinned()
                    }

                    ClarityButton {
                        Layout.fillWidth: true
                        variant: "ghost"
                        implicitHeight: 34
                        iconSource: (root.appController && root.appController.selectedRoomIsArchived)
                                    ? ClarityIcons.actionUnarchive : ClarityIcons.actionArchive
                        text: (root.appController && root.appController.selectedRoomIsArchived)
                              ? ClarityStrings.inspectorUnarchiveChat : ClarityStrings.inspectorArchiveChat
                        onClicked: if (root.appController) root.appController.toggleSelectedRoomArchived()
                    }

                    ClarityButton {
                        objectName: "leaveGroupButton"
                        visible: root.isGroup
                        Layout.fillWidth: true
                        Layout.bottomMargin: ClarityTokens.space_s12
                        variant: "ghost"
                        destructive: true
                        implicitHeight: 34
                        iconSource: ClarityIcons.statusLogOut
                        text: ClarityStrings.inspectorLeaveGroup
                    }
                }
            }
        }
    }
}
