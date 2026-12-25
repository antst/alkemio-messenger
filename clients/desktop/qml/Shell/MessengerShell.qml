import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Alkemio Clarity 3-column Desktop Shell backed 100% by canonical ClarityTokens/Strings/Commands/Icons.
Item {
    id: root

    property var appController: null
    readonly property bool isDockedCallStage: Boolean(root.appController && root.appController.callSurfaceMode === "stage")

    signal openLightboxRequested(var items, int startIndex)
    signal openQuickSwitcherRequested()
    signal openSettingsRequested(string tabId)

    function openSettings(tabId) {
        openSettingsRequested(tabId || "general")
    }

    function openNewFolderDialog() {
        folderEditorDialog.openCreate("")
    }

    function openEditFolderDialog(folderId) {
        folderEditorDialog.openEdit(folderId)
    }

    function showVisualQaReactorAndHover() {
        qaShowcaseTimer.start()
    }

    function showVisualQaCustomFolders() {
        if (root.appController) {
            root.appController.selectFolder("folder-launch")
        }
        Qt.callLater(folderStrip.scrollToEnd)
    }

    function showVisualQaFolderEditor() {
        folderEditorDialog.openCreate("room-core-team")
    }

    function showVisualQaNotificationsFeed() {
        if (root.appController) {
            root.appController.activeNavSection = "notifications"
            root.appController.refreshNotificationsFeed(false)
        }
    }

    function showVisualQaActivityEmpty() {
        if (root.appController) {
            root.appController.activeNavSection = "notifications"
            root.appController.refreshNotificationsFeed(false)
            root.appController.clearNotificationSelection()
        }
    }

    function showVisualQaActivityMemo() {
        if (root.appController) {
            root.appController.activeNavSection = "notifications"
            root.appController.refreshNotificationsFeed(false)
            root.appController.selectNotification("notif-1")
        }
    }

    function showVisualQaActivitySpace() {
        if (root.appController) {
            root.appController.activeNavSection = "notifications"
            root.appController.refreshNotificationsFeed(false)
            root.appController.selectNotification("notif-4")
        }
    }

    function showVisualQaSpacesSwitcher() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.clearSpaceLens()
        }
    }

    function showVisualQaSpacesLensOutline() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.activateSpaceLens("space-coastal")
            root.appController.openSpaceOutline()
        }
    }

    function showVisualQaSpacesPollQuote() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.activateSpaceLens("space-coastal")
            root.appController.selectSpacePost("post-coastal-poll")
            root.appController.openSpaceDiscussion("room-post-callout-comments", "Choose a pilot location", "comments")
            qaPollSelectTimer.restart()
        }
    }

    Timer {
        id: qaPollSelectTimer
        interval: 90
        repeat: false
        onTriggered: {
            spaceWorkCanvas.togglePollOption("opt-rotterdam")
        }
    }

    function showVisualQaSpacesReviewMode() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.activateSpaceLens("space-coastal")
            root.appController.enterReviewMode("post-coastal-callout")
            root.appController.openSpaceDiscussion("room-post-callout-comments", "Rotterdam South — Floating Breakwater", "comments")
            // Step to Response 2 / 3 so QA verifies rebound Discussion drawer!
            root.appController.stepSpaceResponse(1)
        }
    }

    function showVisualQaSpacesSidebarSwitcher() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.activateSpaceLens("space-coastal")
            root.appController.selectSpacePost("post-coastal-callout")
            // Re-tap Spaces rail -> sidebar-only Switcher keeping active post open in canvas!
            root.appController.onSpacesRailClicked()
        }
    }

    function showVisualQaSpacesDockedMemo() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "spaces"
            root.appController.activateSpaceLens("space-coastal")
            root.appController.selectSpacePost("post-coastal-criteria")
            root.appController.openSpaceDiscussion("room-post-callout-comments", "Evaluation criteria", "comments")
            root.appController.dockMemoInSpace(
                "doc-memo-policy",
                "Climate Lab Policy Sprint",
                "https://alkem.io/climate-lab/collaboration/policy-sprint",
                "room-post-callout-comments")
        }
    }

    function showVisualQaActivityBriefing() {
        if (root.appController) {
            root.appController.activeNavSection = "notifications"
            root.appController.seedActivityStillOpenForDemo()
            root.appController.seedGroupedActivityRepliesForDemo()
            root.appController.selectNotification("notif-reply-group-2")
        }
    }

    function showVisualQaActivityBriefingExpanded() {
        if (root.appController) {
            root.appController.updatePreference("experimentalSpacesEnabled", true)
            root.appController.activeNavSection = "notifications"
            root.appController.seedActivityStillOpenForDemo()
            root.appController.seedGroupedActivityRepliesForDemo()
            if (root.appController.notifications) {
                const entries = root.appController.notifications.briefingEntries
                for (let i = 0; i < entries.length; ++i) {
                    if (entries[i] && entries[i].entryType === "group" && entries[i].groupId) {
                        root.appController.notifications.setGroupExpanded(String(entries[i].groupId), true)
                        break
                    }
                }
            }
            root.appController.selectNotification("poll:post-coastal-poll")
        }
    }

    function showVisualQaContactInfo() {
        if (root.appController) {
            root.appController.activeNavSection = "chats"
            root.appController.selectRoom("room-maya")
            root.appController.inspectorMode = "info"
        }
    }

    function openProfileEditor() {
        profileEditorDialog.openProfileEditor()
    }

    function showVisualQaProfileEditor() {
        if (root.appController) {
            root.appController.activeNavSection = "chats"
        }
        profileEditorDialog.openProfileEditor()
    }

    function showVisualQaInspectorShared(tabName) {
        if (root.appController) {
            root.appController.activeNavSection = "chats"
            root.appController.selectRoom("room-core-team")
            root.appController.inspectorMode = "info"
            root.appController.openSharedContentTab(tabName)
        }
    }

    function showVisualQaCallStageGrid() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(258)
    }

    function showVisualQaCallStageDevices() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.seedDemoCallDevices()
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(258)
        qaCallDevicesTimer.restart()
    }

    Timer {
        id: qaCallDevicesTimer
        interval: 90
        repeat: false
        onTriggered: callStageOverlay.openDeviceFlyoutForQa()
    }

    function showVisualQaReadByPopover() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        qaReadByTimer.restart()
    }

    Timer {
        id: qaReadByTimer
        interval: 90
        repeat: false
        onTriggered: {
            timelineListView.scrollToBottom()
            const lastItem = timelineListView.itemAtIndex(timelineListView.count - 1)
            if (lastItem && root.appController) {
                const anchor = typeof lastItem.readByAnchorItem === "function" ? lastItem.readByAnchorItem() : lastItem
                const readers = root.appController.listMessageReaders("room-core-team", "msg-core-5")
                readByPopover.openForReaders(anchor || lastItem, "msg-core-5", readers)
            }
        }
    }

    function showVisualQaReadByContextMenu() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        qaReadByContextMenuTimer.restart()
    }

    Timer {
        id: qaReadByContextMenuTimer
        interval: 90
        repeat: false
        onTriggered: {
            timelineListView.scrollToBottom()
            const lastItem = timelineListView.itemAtIndex(timelineListView.count - 1)
            if (lastItem && root.appController) {
                const anchor = typeof lastItem.readByAnchorItem === "function" ? lastItem.readByAnchorItem() : lastItem
                const info = root.appController.timeline.messageInfo("msg-core-5")
                messageMoreMenu.openForMessage(anchor || lastItem, info)
            }
        }
    }

    function showVisualQaUnifiedQuoteReply() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        qaScrollBottomTimer.restart()
    }

    Timer {
        id: qaScrollBottomTimer
        interval: 90
        repeat: false
        onTriggered: timelineListView.scrollToBottom()
    }

    function showVisualQaReorderedFolders() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.reorderChatFolders(["folder-launch", "all", "groups", "unread", "people", "folder-clients"])
        root.appController.selectFolder("folder-launch")
    }

    function showVisualQaCallStageShareFocus() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(402)
        root.appController.startScreenShare("screen-1", "Primary Display (2560 × 1440)", true, true, "text")
    }

    function showVisualQaCallRemoteShareFocus() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(315)
        root.appController.setRemoteScreenShareForDemo("actor-maya", true)
        root.appController.setCallChatUnreadCountForDemo(2)
    }

    function showVisualQaCallGridShareTile() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(322)
        root.appController.setRemoteScreenShareForDemo("actor-maya", true)
        root.appController.setCallLayoutMode("grid")
        root.appController.setCallChatUnreadCountForDemo(2)
    }

    function showVisualQaCallDockedChat() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(264)
        root.appController.setCallChatVisible(true)
    }

    function showVisualQaCallUndockedChat() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(278)
        root.appController.setCallChatVisible(true)
        root.appController.undockCallWindow()
        root.appController.selectRoom("room-maya")
    }

    function showVisualQaCallMinimizedAndIncoming() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.joinRoomCall("room-core-team", false)
        root.appController.setCallElapsedSecondsForDemo(194)
        root.appController.minimizeCallStage()
        root.appController.selectRoom("room-maya")
        root.appController.triggerIncomingCall(
            "room-sofia", "Sofia Morales", "Sofia Morales", "SM", 4, true)
    }

    function showVisualQaRichThread() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        root.appController.openThread("msg-core-2")
    }

    function showVisualQaComposerEmojiMentions() {
        if (!root.appController) return
        root.appController.activeNavSection = "chats"
        root.appController.selectRoom("room-core-team")
        qaComposerTimer.restart()
    }

    Timer {
        id: qaComposerTimer
        interval: 90
        repeat: false
        onTriggered: {
            mainComposer.triggerMentionForQa("Hey @")
            mainComposer.openEmojiPickerForQa()
        }
    }

    function showVisualQaGroupInfo() {
        if (root.appController) {
            root.appController.activeNavSection = "chats"
            root.appController.selectRoom("room-core-team")
            root.appController.inspectorMode = "info"
        }
    }

    // Invoked exclusively by `--scene reactor` offscreen Visual QA (never started in normal usage).
    Timer {
        id: qaShowcaseTimer
        interval: 90
        repeat: false
        onTriggered: {
            timelineListView.scrollToBottom()
            const midItem = timelineListView.itemAtIndex(1)
            const lastItem = timelineListView.itemAtIndex(timelineListView.count - 1)
            if (midItem) {
                timelineHoverToolbar.targetMessageId = "msg-maya-2"
                timelineHoverToolbar.anchorRowY = midItem.mapToItem(timelineListView, 0, 0).y
                timelineHoverToolbar.anchorRowHeight = midItem.height
                timelineHoverToolbar.contentTrailingX = midItem.measuredContentTrailingX()
                timelineHoverToolbar.active = true
            }
            // Anchor ReactorFlyout directly to the real measured `🎉 3` pill via ClarityFlyout math!
            const pillAnchor = lastItem ? lastItem.firstReactionPillItem() : null
            reactorFlyout.openForPill(pillAnchor || timelineListView, [
                { emoji: "🎉", displayName: "Maya Lin", isSelf: false, monogram: "ML", colorIndex: 1 },
                { emoji: "🎉", displayName: "Liam Patel", isSelf: false, monogram: "LP", colorIndex: 2 },
                { emoji: "🎉", displayName: "Noah Kim", isSelf: false, monogram: "NK", colorIndex: 4 },
                { emoji: "🔥", displayName: "You", isSelf: true, monogram: "AM", colorIndex: 0 }
            ], "all")
        }
    }

    readonly property bool inspectorOpen: appController && appController.inspectorMode.length > 0

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // 1. Left Mode Rail (64 px)
        Rectangle {
            Layout.preferredWidth: ClarityTokens.layout_railWidth
            Layout.fillHeight: true
            color: ClarityTokens.surfaceRail

            ColumnLayout {
                anchors.fill: parent
                anchors.topMargin: ClarityTokens.space_s12
                anchors.bottomMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s12

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 34
                    Layout.preferredHeight: 34
                    radius: ClarityTokens.radius_r10
                    color: "#FFFFFF"
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator

                    Image {
                        anchors.centerIn: parent
                        width: 26
                        height: 26
                        source: "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"
                        sourceSize.width: 52
                        sourceSize.height: 52
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                    }
                }

                // Chats section pill with effective unread badge
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44

                    ClarityButton {
                        anchors.fill: parent
                        variant: "icon"
                        active: !root.appController || root.appController.activeNavSection === "chats"
                        cornerRadius: ClarityTokens.radius_r10
                        iconSource: ClarityIcons.navChats
                        accessibleLabel: ClarityStrings.navChats
                        onClicked: if (root.appController) root.appController.activeNavSection = "chats"
                    }

                    ClarityBadge {
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.topMargin: -2
                        anchors.rightMargin: -2
                        count: root.appController ? root.appController.effectiveBadgeCount : 0
                    }
                }

                // Spaces personal switcher & lens mode (WP-M7 / ADR-0018 — gated by experimentalSpacesEnabled)
                Item {
                    visible: Boolean(root.appController && root.appController.experimentalSpacesEnabled)
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44

                    ClarityButton {
                        objectName: "railSpacesBtn"
                        anchors.fill: parent
                        variant: "icon"
                        active: root.appController && root.appController.activeNavSection === "spaces"
                        cornerRadius: ClarityTokens.radius_r10
                        iconSource: ClarityIcons.navSpaces
                        accessibleLabel: ClarityStrings.spacesTitle
                        ToolTip.visible: hovered
                        ToolTip.text: ClarityStrings.spacesTitle
                        onClicked: if (root.appController) {
                            if (typeof root.appController.onSpacesRailClicked === "function") {
                                root.appController.onSpacesRailClicked()
                            } else {
                                root.appController.activeNavSection = "spaces"
                                root.appController.clearSpaceLens()
                            }
                        }
                    }
                }

                // Alkemio In-App Activity Briefing bell with authoritative `Needs you` badge (`WP-M7-1e`)
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44

                    ClarityButton {
                        objectName: "railNotificationsBtn"
                        anchors.fill: parent
                        variant: "icon"
                        active: root.appController && root.appController.activeNavSection === "notifications"
                        cornerRadius: ClarityTokens.radius_r10
                        iconSource: ClarityIcons.navActivity
                        accessibleLabel: ClarityStrings.a11yOpenNotifications
                        onClicked: if (root.appController) root.appController.activeNavSection = "notifications"
                    }

                    ClarityBadge {
                        objectName: "railActivityBadge"
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.topMargin: -2
                        anchors.rightMargin: -2
                        count: root.appController
                               ? (root.appController.activityBadgeCount !== undefined
                                  ? root.appController.activityBadgeCount
                                  : (root.appController.notifications ? root.appController.notifications.unreadCount : 0))
                               : 0
                    }
                }

                // Hairline divider before locally Pinned Space Lens chips (`ADR-0018`)
                Rectangle {
                    objectName: "railPinnedSpacesDivider"
                    visible: Boolean(root.appController && root.appController.experimentalSpacesEnabled &&
                                     root.appController.pinnedSpaces && root.appController.pinnedSpaces.length > 0)
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 28
                    Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                // Compact locally-pinned Space Lens chips (NEVER subscribes to Matrix rooms!)
                Repeater {
                    model: (root.appController && root.appController.experimentalSpacesEnabled &&
                            root.appController.pinnedSpaces) ? root.appController.pinnedSpaces : []

                    Rectangle {
                        required property var modelData
                        readonly property string sid: modelData.id ? String(modelData.id) : ""
                        readonly property bool lensActive: Boolean(
                            root.appController && root.appController.activeNavSection === "spaces" &&
                            root.appController.activeSpaceLensId === sid)

                        objectName: "railPinnedSpaceChip_" + sid
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 38
                        Layout.preferredHeight: 38
                        radius: ClarityTokens.radius_r10
                        color: lensActive ? ClarityTokens.surfaceSelected
                                          : (chipHover.hovered ? ClarityTokens.surfaceHover : "transparent")
                        border.width: lensActive ? 1.5 : 0
                        border.color: ClarityTokens.accent

                        HoverHandler { id: chipHover }

                        ClarityAvatar {
                            anchors.centerIn: parent
                            size: 28
                            monogram: modelData.avatar_monogram ? String(modelData.avatar_monogram) : "S"
                            colorIndex: modelData.avatar_color_index !== undefined ? modelData.avatar_color_index : 1
                        }

                        ToolTip {
                            visible: chipHover.hovered
                            contentItem: Text {
                                textFormat: Text.PlainText
                                text: modelData.display_name ? String(modelData.display_name) : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_caption
                            }
                            background: Rectangle {
                                radius: ClarityTokens.radius_r6
                                color: ClarityTokens.surfaceOverlay
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.separator
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            Accessible.role: Accessible.Button
                            Accessible.name: modelData.display_name ? String(modelData.display_name) : ClarityStrings.spacesTitle
                            onClicked: if (root.appController && sid.length > 0) {
                                root.appController.activateSpaceLens(sid)
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }

                ClarityButton {
                    objectName: "railSettingsBtn"
                    Layout.alignment: Qt.AlignHCenter
                    variant: "icon"
                    iconSource: ClarityIcons.navSettings
                    accessibleLabel: ClarityStrings.a11yOpenSettings
                    onClicked: root.openSettings("general")
                }

                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36

                    ClarityAvatar {
                        anchors.centerIn: parent
                        mxcUri: (root.appController && root.appController.myProfile && root.appController.myProfile.avatarMxcUri)
                                ? root.appController.myProfile.avatarMxcUri : ""
                        monogram: (root.appController && root.appController.myProfile && root.appController.myProfile.avatarMonogram)
                                  ? root.appController.myProfile.avatarMonogram : "AM"
                        colorIndex: (root.appController && root.appController.myProfile && root.appController.myProfile.avatarColorIndex !== undefined)
                                    ? root.appController.myProfile.avatarColorIndex : 0
                        size: ClarityTokens.avatar_compact
                        online: true
                        ringColor: ClarityTokens.surfaceRail
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: width / 2
                        color: "transparent"
                        border.width: selfAvatarArea.containsMouse ? 1.5 : 0
                        border.color: ClarityTokens.accent
                    }

                    MouseArea {
                        id: selfAvatarArea
                        objectName: "railSelfAvatarBtn"
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        Accessible.role: Accessible.Button
                        Accessible.name: ClarityStrings.a11yEditProfile
                        onClicked: root.openProfileEditor()
                    }
                }
            }

            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // 2-3. ADR-0016 Section-Owned Activity Master-Detail SplitView (Activity Sidebar | Activity Detail Canvas)
        SplitView {
            id: activitySplitView
            objectName: "activitySplitView"
            visible: root.appController && root.appController.activeNavSection === "notifications"
            Layout.fillWidth: true
            Layout.fillHeight: true
            orientation: Qt.Horizontal

            handle: Rectangle {
                implicitWidth: 1
                color: ClarityTokens.separator
            }

            NotificationsFeedPane {
                id: activitySidebarPane
                objectName: "activitySidebarPane"
                SplitView.minimumWidth: ClarityTokens.layout_sidebarMinWidth
                SplitView.preferredWidth: root.appController ? root.appController.sidebarWidth : ClarityTokens.layout_sidebarDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_sidebarMaxWidth
                SplitView.fillHeight: true
                appController: root.appController

                onWidthChanged: {
                    if (visible && root.appController && width >= ClarityTokens.layout_sidebarMinWidth) {
                        activitySidebarWidthSaveTimer.restart()
                    }
                }

                Timer {
                    id: activitySidebarWidthSaveTimer
                    interval: 150
                    repeat: false
                    onTriggered: {
                        if (root.appController && activitySidebarPane.width >= ClarityTokens.layout_sidebarMinWidth) {
                            root.appController.sidebarWidth = Math.round(activitySidebarPane.width)
                        }
                    }
                }
            }

            ActivityDetailPane {
                id: activityDetailCanvas
                SplitView.fillWidth: true
                SplitView.fillHeight: true
                appController: root.appController
            }
        }

        // 2-4. WP-M7 / ADR-0018 Native Spaces Lens Workbench + 4-Tier Responsive Docked Memo Layout
        Item {
            id: spacesWorkbenchContainer
            objectName: "spacesWorkbenchContainer"
            visible: Boolean(root.appController && root.appController.experimentalSpacesEnabled &&
                             root.appController.activeNavSection === "spaces")
            Layout.fillWidth: true
            Layout.fillHeight: true

            property bool dockedSidebarOverrideOpen: false
            readonly property bool dockedMemoActive: Boolean(root.appController && root.appController.hasDockedMemo)
            readonly property string dockedMemoLayoutMode: {
                if (!dockedMemoActive) return "full_workbench"
                if (root.appController && typeof root.appController.resolveDockedMemoLayout === "function") {
                    return root.appController.resolveDockedMemoLayout(Math.round(root.width))
                }
                if (root.width >= 1640) return "full_workbench"
                if (root.width >= 1340) return "auto_hide_sidebar"
                if (root.width >= 1000) return "reference_strip_side_discussion"
                return "reference_strip_overlay_drawer"
            }
            readonly property bool sidebarEffectiveVisible:
                !dockedMemoActive ||
                dockedMemoLayoutMode === "full_workbench" ||
                dockedSidebarOverrideOpen ||
                Boolean(root.appController && (root.appController.spacesSwitcherOpen || root.appController.spaceReviewMode))
            readonly property bool discussionOverlayMode:
                dockedMemoActive && dockedMemoLayoutMode === "reference_strip_overlay_drawer"
            readonly property bool discussionVisible:
                Boolean(root.appController && root.appController.spaceDiscussionVisible)

            onDockedMemoActiveChanged: if (!dockedMemoActive) dockedSidebarOverrideOpen = false
            onDockedMemoLayoutModeChanged: dockedSidebarOverrideOpen = false

            SplitView {
                id: spacesSplitView
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.rightMargin: (!spacesWorkbenchContainer.discussionOverlayMode && spacesWorkbenchContainer.discussionVisible)
                                     ? spaceDiscussionPane.width : 0
                orientation: Qt.Horizontal

                handle: Rectangle {
                    implicitWidth: 1
                    color: ClarityTokens.separator
                }

                SpacesSidebarPane {
                    id: spacesSidebarPane
                    visible: spacesWorkbenchContainer.sidebarEffectiveVisible
                    SplitView.minimumWidth: ClarityTokens.layout_sidebarMinWidth
                    SplitView.preferredWidth: root.appController ? root.appController.sidebarWidth : ClarityTokens.layout_sidebarDefaultWidth
                    SplitView.maximumWidth: ClarityTokens.layout_sidebarMaxWidth
                    SplitView.fillHeight: true
                    appController: root.appController
                }

                SpaceWorkCanvas {
                    id: spaceWorkCanvas
                    SplitView.fillWidth: true
                    SplitView.fillHeight: true
                    appController: root.appController
                    dockedMemoLayoutMode: spacesWorkbenchContainer.dockedMemoLayoutMode
                    dockedSidebarVisible: spacesWorkbenchContainer.sidebarEffectiveVisible
                    onToggleDockedSidebarRequested: {
                        spacesWorkbenchContainer.dockedSidebarOverrideOpen = !spacesWorkbenchContainer.dockedSidebarOverrideOpen
                    }
                }

                SpaceOutlineDrawer {
                    id: spaceOutlinePane
                    visible: Boolean(root.appController && root.appController.spaceOutlineVisible &&
                                     !root.appController.spaceDiscussionVisible)
                    SplitView.preferredWidth: 340
                    SplitView.minimumWidth: 280
                    SplitView.maximumWidth: 440
                    SplitView.fillHeight: true
                    appController: root.appController
                }
            }

            // Subtle overlay scrim ONLY in `<1000` overlay-drawer tier when Discussion is open
            Rectangle {
                visible: spacesWorkbenchContainer.discussionOverlayMode && spacesWorkbenchContainer.discussionVisible
                anchors.fill: parent
                z: 25
                color: Qt.rgba(0, 0, 0, 0.24)

                MouseArea {
                    anchors.fill: parent
                    onClicked: if (root.appController) root.appController.closeSpaceDiscussion()
                }
            }

            // Single persistent SpaceDiscussionDrawer across ALL 4 docked Memo tiers:
            // side-by-side for >= 1000 px, overlay drawer for < 1000 px — NEVER closes or loses draft on dock/resize!
            SpaceDiscussionDrawer {
                id: spaceDiscussionPane
                visible: spacesWorkbenchContainer.discussionVisible
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Math.min(340, Math.max(280, Math.round(parent.width * 0.32)))
                z: spacesWorkbenchContainer.discussionOverlayMode ? 30 : 5
                drawerTitle: (root.appController && root.appController.spaceDiscussionTitle)
                             ? root.appController.spaceDiscussionTitle : ClarityStrings.spacesDiscussion
                timelineModel: root.appController ? root.appController.spaceDiscussionTimeline : null
                highlightedMessageId: (root.appController && root.appController.spaceDiscussionHighlightedMessageId)
                                      ? root.appController.spaceDiscussionHighlightedMessageId : ""
                roomId: (root.appController && root.appController.spaceDiscussionRoomId)
                        ? root.appController.spaceDiscussionRoomId : ""
                authState: (root.appController && root.appController.authState) ? root.appController.authState : "ready"
                signalOwner: root.appController
                acceptMainWorkbenchQuotes: true
                watchVisible: true
                isWatched: Boolean(root.appController && root.appController.spaceDiscussionRoomWatched)
                onToggleWatch: function() {
                    if (root.appController && root.appController.spaceDiscussionRoomId) {
                        root.appController.toggleRoomWatched(
                            root.appController.spaceDiscussionRoomId,
                            root.appController.activeSpaceLensId,
                            "comments",
                            root.appController.spaceDiscussionTitle)
                    }
                }
                onSendMessage: function(txt) {
                    if (root.appController) root.appController.sendSpaceDiscussionMessage(txt)
                }
                onCloseRequested: function() {
                    if (root.appController) root.appController.closeSpaceDiscussion()
                }
                onLinkClicked: (url) => {
                    if (root.appController && typeof root.appController.openLink === "function") {
                        root.appController.openLink(url)
                    }
                }
            }

            // One-time Welcome dialog overlaid on first Space visit
            SpaceWelcomeDialog {
                visible: Boolean(root.appController && root.appController.spaceWelcomeVisible)
                anchors.fill: parent
                z: 40
                appController: root.appController
            }

            // WP-M7-2 overlays: Post/Response Composer, Scoped Search, and Membership Application
            SpacePostComposerDialog {
                appController: root.appController
            }
            SpaceSearchDialog {
                appController: root.appController
            }
            SpaceApplyDialog {
                appController: root.appController
            }
        }

        // 2-4. Resizable SplitView for Chats (Sidebar | Active Chat Canvas | Optional Inspector)
        SplitView {
            id: chatsSplitView
            objectName: "chatsSplitView"
            visible: !root.appController || root.appController.activeNavSection === "chats"
            Layout.fillWidth: true
            Layout.fillHeight: true
            orientation: Qt.Horizontal

            handle: Rectangle {
                implicitWidth: 1
                color: ClarityTokens.separator
            }

            // 2. Contextual Sidebar (280-360 px, default 300 px per Clarity spec; width persisted via QSettings)
            Rectangle {
                id: sidebarPane
                objectName: "chatListSidebarPane"
                SplitView.minimumWidth: ClarityTokens.layout_sidebarMinWidth
                SplitView.preferredWidth: root.appController ? root.appController.sidebarWidth : ClarityTokens.layout_sidebarDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_sidebarMaxWidth
                SplitView.fillHeight: true
                color: ClarityTokens.surfaceSidebar

                onWidthChanged: {
                    if (visible && root.appController && width >= ClarityTokens.layout_sidebarMinWidth) {
                        sidebarWidthSaveTimer.restart()
                    }
                }

                Timer {
                    id: sidebarWidthSaveTimer
                    interval: 150
                    repeat: false
                    onTriggered: {
                        if (root.appController && sidebarPane.width >= ClarityTokens.layout_sidebarMinWidth) {
                            root.appController.sidebarWidth = Math.round(sidebarPane.width)
                        }
                    }
                }

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    Rectangle {
                        visible: root.appController && root.appController.syncBannerText.length > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 28
                        color: ClarityTokens.warning

                        Text {
                            anchors.centerIn: parent
                            text: root.appController ? root.appController.syncBannerText : ""
                            color: "#FFFFFF"
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            font.weight: Font.Medium
                        }
                    }

                    // 52 px Sidebar Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: ClarityTokens.layout_headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            Text {
                                Layout.fillWidth: true
                                text: ClarityStrings.navChats
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_title
                                font.weight: ClarityTokens.fontWeight_title
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionNewChat
                                accessibleLabel: ClarityStrings.chatlistNewChat
                            }
                        }
                    }

                    // Search field
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 38
                        Layout.leftMargin: ClarityTokens.space_s12
                        Layout.rightMargin: ClarityTokens.space_s12

                        TextField {
                            id: chatSearchField
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            height: 30
                            placeholderText: ClarityStrings.chatlistSearchPlaceholder
                            color: ClarityTokens.textPrimary
                            placeholderTextColor: ClarityTokens.textTertiary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            leftPadding: ClarityTokens.space_s12
                            rightPadding: 44
                            onTextChanged: {
                                if (root.appController) root.appController.rooms.searchQuery = text
                            }

                            background: Rectangle {
                                radius: ClarityTokens.radius_r10
                                color: ClarityTokens.surfaceRaised
                                border.width: chatSearchField.activeFocus ? 1.5 : 0
                                border.color: ClarityTokens.accent
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.rightMargin: ClarityTokens.space_s8
                                anchors.verticalCenter: parent.verticalCenter
                                visible: chatSearchField.text.length === 0
                                text: ClarityCommands.chord_quickSwitcher
                                color: ClarityTokens.textTertiary
                                font.pixelSize: ClarityTokens.fontSize_caption

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.openQuickSwitcherRequested()
                                }
                            }
                        }
                    }

                    // Data-driven Unified Folder Strip (Built-ins + Custom Chat Folders, Clarity §6.2-§6.3)
                    FolderStrip {
                        id: folderStrip
                        Layout.fillWidth: true
                        appController: root.appController
                        onNewFolderRequested: folderEditorDialog.openCreate("")
                        onEditFolderRequested: (folderId) => folderEditorDialog.openEdit(folderId)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                        color: ClarityTokens.separator
                    }

                    // Chat List (60 px rows, 44 px avatar)
                    ListView {
                        id: chatListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true
                        Accessible.role: Accessible.List
                        Accessible.name: ClarityStrings.a11yChatList
                        topMargin: ClarityTokens.space_s4
                        bottomMargin: ClarityTokens.space_s8
                        model: root.appController ? root.appController.rooms : null

                        delegate: Item {
                            id: chatRowDelegate
                            required property string roomId
                            required property string title
                            required property string avatarMxc
                            required property string avatarMonogram
                            required property int avatarColorIndex
                            required property int unreadCount
                            required property int highlightCount
                            required property string preview
                            required property string timestampText
                            required property bool isPinned
                            required property bool isMuted
                            required property bool isMarkedUnread
                            required property string draftText
                            required property bool isTyping
                            required property string typingText
                            required property bool isOnline
                            required property string presence
                            required property bool hasActiveCall
                            required property var folderIds

                            readonly property bool isSelected: root.appController && root.appController.selectedRoomId === roomId

                            width: ListView.view.width
                            height: 60

                            Rectangle {
                                anchors.fill: parent
                                anchors.leftMargin: ClarityTokens.space_s8
                                anchors.rightMargin: ClarityTokens.space_s8
                                anchors.topMargin: 1
                                anchors.bottomMargin: 1
                                radius: ClarityTokens.radius_r10
                                color: chatRowDelegate.isSelected
                                       ? ClarityTokens.surfaceSelected
                                       : (rowMouse.containsMouse ? ClarityTokens.surfaceHover : "transparent")

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: ClarityTokens.space_s8
                                    anchors.rightMargin: ClarityTokens.space_s12
                                    spacing: ClarityTokens.space_s12

                                    ClarityAvatar {
                                        mxcUri: chatRowDelegate.avatarMxc
                                        monogram: chatRowDelegate.avatarMonogram
                                        colorIndex: chatRowDelegate.avatarColorIndex
                                        size: ClarityTokens.avatar_list
                                        presence: chatRowDelegate.presence
                                        ringColor: ClarityTokens.surfaceSidebar
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: ClarityTokens.space_s2

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s4

                                            Text {
                                                Layout.fillWidth: true
                                                text: chatRowDelegate.title
                                                color: ClarityTokens.textPrimary
                                                font.pixelSize: ClarityTokens.fontSize_rowTitle
                                                font.weight: ClarityTokens.fontWeight_rowTitle
                                                elide: Text.ElideRight
                                            }

                                            ClarityIcon {
                                                visible: chatRowDelegate.isMuted
                                                iconUrl: ClarityIcons.actionMute
                                                size: 13
                                                color: ClarityTokens.textTertiary
                                            }

                                            Text {
                                                text: chatRowDelegate.timestampText
                                                color: chatRowDelegate.isSelected
                                                       ? (ClarityTokens.dark ? ClarityTokens.textSecondary : "#38434D")
                                                       : ClarityTokens.textTertiary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: ClarityTokens.space_s8

                                            readonly property bool showDraft: !chatRowDelegate.hasActiveCall &&
                                                                              !chatRowDelegate.isTyping &&
                                                                              chatRowDelegate.draftText.length > 0

                                            RowLayout {
                                                visible: parent.showDraft
                                                Layout.fillWidth: true
                                                spacing: ClarityTokens.space_s4

                                                Text {
                                                    text: ClarityStrings.chatlistDraftPrefix
                                                    color: ClarityTokens.danger
                                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: chatRowDelegate.draftText
                                                    color: ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                                    elide: Text.ElideRight
                                                }
                                            }

                                            Text {
                                                visible: !parent.showDraft
                                                Layout.fillWidth: true
                                                text: {
                                                    if (chatRowDelegate.hasActiveCall) return ClarityStrings.chatlistInCall
                                                    if (chatRowDelegate.isTyping) {
                                                        return chatRowDelegate.typingText.length > 0
                                                               ? chatRowDelegate.typingText
                                                               : ClarityStrings.chatlistTyping
                                                    }
                                                    return chatRowDelegate.preview
                                                }
                                                color: {
                                                    if (chatRowDelegate.hasActiveCall) {
                                                        return ClarityTokens.dark ? ClarityTokens.success : "#126B38"
                                                    }
                                                    if (chatRowDelegate.isTyping) return ClarityTokens.accent
                                                    if (chatRowDelegate.unreadCount > 0 && !chatRowDelegate.isMuted) return ClarityTokens.textPrimary
                                                    return ClarityTokens.textSecondary
                                                }
                                                font.pixelSize: ClarityTokens.fontSize_secondary
                                                elide: Text.ElideRight
                                            }

                                            ClarityBadge {
                                                visible: chatRowDelegate.highlightCount > 0
                                                customText: "@"
                                            }

                                            ClarityBadge {
                                                count: chatRowDelegate.unreadCount
                                                muted: chatRowDelegate.isMuted
                                                dotOnly: chatRowDelegate.unreadCount === 0 && chatRowDelegate.isMarkedUnread
                                            }

                                            ClarityIcon {
                                                visible: chatRowDelegate.isPinned && chatRowDelegate.unreadCount === 0 && !chatRowDelegate.isMarkedUnread
                                                iconUrl: ClarityIcons.actionPin
                                                size: 13
                                                color: ClarityTokens.textTertiary
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    id: rowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onClicked: (mouse) => {
                                        if (mouse.button === Qt.RightButton) {
                                            chatRowContextMenu.openForRoom(
                                                chatRowDelegate,
                                                chatRowDelegate.roomId,
                                                chatRowDelegate.folderIds || []
                                            )
                                        } else if (root.appController) {
                                            if (root.appController.callSurfaceMode === "stage" &&
                                                chatRowDelegate.roomId !== root.appController.callRoomId) {
                                                root.appController.minimizeCallStage()
                                            }
                                            root.appController.selectRoom(chatRowDelegate.roomId)
                                        }
                                    }
                                }
                            }
                        }

                        // Calm empty-folder / empty-list state (Clarity §6.5)
                        Column {
                            visible: chatListView.count === 0
                            anchors.centerIn: parent
                            width: Math.min(220, parent.width - ClarityTokens.space_s32)
                            spacing: ClarityTokens.space_s8

                            Text {
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.Wrap
                                text: {
                                    const fid = root.appController ? root.appController.selectedFolderId : "all"
                                    if (fid === "unread") return ClarityStrings.chatlistEmptyUnread
                                    if (fid === "people") return ClarityStrings.chatlistEmptyPeople
                                    if (fid === "groups") return ClarityStrings.chatlistEmptyGroups
                                    if (fid === "all") return ClarityStrings.chatlistEmptyAll
                                    return ClarityStrings.foldersEmptyTitle
                                }
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                font.weight: Font.Medium
                            }

                            Text {
                                visible: root.appController &&
                                         ["all", "unread", "people", "groups"].indexOf(root.appController.selectedFolderId) < 0
                                width: parent.width
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.Wrap
                                text: ClarityStrings.foldersEmptyBody
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                            }
                        }
                    }

                    // Compact Minimized Call Card pinned to bottom of chat sidebar (survives room switches)
                    MinimizedCallCard {
                        objectName: "sidebarMinimizedCallCard"
                        Layout.fillWidth: true
                        Layout.margins: visible ? ClarityTokens.space_s8 : 0
                        appController: root.appController
                    }
                }
            }

            // 3. Active Chat Canvas (Col 2 when no docked call stage is active)
            Rectangle {
                visible: !root.isDockedCallStage
                SplitView.fillWidth: true
                SplitView.minimumWidth: 420
                SplitView.fillHeight: true
                color: ClarityTokens.surfaceCanvas

                ColumnLayout {
                    anchors.fill: parent
                    spacing: 0

                    // 52 px Chat Header
                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: ClarityTokens.layout_headerHeight

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s12

                            ClarityAvatar {
                                monogram: root.appController ? root.appController.selectedRoomMonogram : ""
                                colorIndex: root.appController ? root.appController.selectedRoomColorIndex : 0
                                size: ClarityTokens.avatar_message
                                presence: root.appController ? root.appController.selectedRoomPresence : ""
                                ringColor: ClarityTokens.surfaceCanvas
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1

                                Text {
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomTitle : ""
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_title
                                    font.weight: ClarityTokens.fontWeight_title
                                    elide: Text.ElideRight
                                }

                                Text {
                                    visible: text.length > 0
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.selectedRoomSubtitle : ""
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    elide: Text.ElideRight
                                }
                            }

                            ClarityButton {
                                objectName: "headerVoiceCallBtn"
                                visible: root.appController && root.appController.selectedRoomCanStartCall &&
                                         (!root.appController.selectedRoomHasActiveCall || (root.appController.hasActiveCall && root.appController.callRoomId === root.appController.selectedRoomId))
                                variant: "icon"
                                iconSource: ClarityIcons.callPhone
                                accessibleLabel: ClarityStrings.a11yStartVoiceCall
                                onClicked: if (root.appController) root.appController.startVoiceCall()
                            }

                            ClarityButton {
                                objectName: "headerVideoCallBtn"
                                visible: root.appController && root.appController.selectedRoomCanStartCall &&
                                         (!root.appController.selectedRoomHasActiveCall || (root.appController.hasActiveCall && root.appController.callRoomId === root.appController.selectedRoomId))
                                variant: "icon"
                                iconSource: ClarityIcons.callVideo
                                accessibleLabel: ClarityStrings.a11yStartVideoCall
                                onClicked: if (root.appController) root.appController.startVideoCall()
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.actionSearch
                                active: root.appController && root.appController.inspectorMode === "search"
                                accessibleLabel: ClarityStrings.a11ySearchInChat
                                onClicked: if (root.appController) root.appController.toggleInspector("search")
                            }

                            ClarityButton {
                                variant: "icon"
                                iconSource: ClarityIcons.messageInfo
                                active: root.appController && root.appController.inspectorMode === "info"
                                accessibleLabel: ClarityStrings.a11yToggleInspector
                                onClicked: if (root.appController) root.appController.toggleInspector("info")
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

                    // Calm 36 px Active Call Strip (ONLY shown when NOT already joined to this room's call & Stage is hidden)
                    Rectangle {
                        objectName: "roomHeaderCallBanner"
                        visible: Boolean(root.appController && root.appController.selectedRoomHasActiveCall &&
                                         root.appController.callSurfaceMode !== "stage" &&
                                         !(root.appController.hasActiveCall && root.appController.callRoomId === root.appController.selectedRoomId))
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        color: Qt.rgba(ClarityTokens.success.r, ClarityTokens.success.g, ClarityTokens.success.b, 0.10)

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s16
                            anchors.rightMargin: ClarityTokens.space_s16
                            spacing: ClarityTokens.space_s12

                            ClarityIcon {
                                iconUrl: ClarityIcons.callPhone
                                size: 15
                                color: ClarityTokens.success
                            }

                            Text {
                                Layout.fillWidth: true
                                text: root.appController ? root.appController.selectedRoomCallSummary : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            ClarityButton {
                                objectName: "roomHeaderCallJoinBtn"
                                visible: Boolean(root.appController && root.appController.supportsLiveCalls)
                                variant: "secondary"
                                implicitHeight: 26
                                text: "Join"
                                onClicked: {
                                    if (root.appController) {
                                        root.appController.joinRoomCall(root.appController.selectedRoomId, false)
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

                    // Virtualised Flat-Grouped Timeline + timeline-level HoverToolbar & ReactorFlyout
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        ListView {
                            id: timelineListView
                            objectName: "timelineListView"
                            anchors.fill: parent
                            clip: true
                            cacheBuffer: 1600
                            Accessible.role: Accessible.List
                            Accessible.name: ClarityStrings.a11yMessageTimeline
                            topMargin: ClarityTokens.space_s12
                            bottomMargin: 0
                            footer: Item { width: 1; height: ClarityTokens.space_s16 }
                            model: root.appController ? root.appController.timeline : null
                            onContentYChanged: timelineHoverToolbar.hideImmediately()

                            property bool pinnedToBottom: true
                            property bool _adjustingGeometry: false
                            property int _pinRetryCount: 0
                            property string _lastRoomId: ""

                            function syncTimelineAtBottom() {
                                if (root.appController && typeof root.appController.setTimelineAtBottom === "function") {
                                    root.appController.setTimelineAtBottom(pinnedToBottom)
                                }
                            }

                            onPinnedToBottomChanged: syncTimelineAtBottom()

                            function updateBottomAnchor() {
                                const desired = Math.max(ClarityTokens.space_s12, height - contentHeight)
                                if (Math.abs(topMargin - desired) > 0.5) {
                                    _adjustingGeometry = true
                                    topMargin = desired
                                    _adjustingGeometry = false
                                }
                            }

                            function pinIfSticky() {
                                updateBottomAnchor()
                                if (pinnedToBottom && count > 0) {
                                    _adjustingGeometry = true
                                    positionViewAtEnd()
                                    _adjustingGeometry = false
                                    if (height > 0 && contentHeight > 0 && !atYEnd && _pinRetryCount < 3) {
                                        _pinRetryCount += 1
                                        Qt.callLater(pinIfSticky)
                                        return
                                    }
                                }
                                _pinRetryCount = 0
                            }

                            function scrollToBottom() {
                                _pinRetryCount = 0
                                pinnedToBottom = true
                                syncTimelineAtBottom()
                                pinIfSticky()
                            }

                            onAtYEndChanged: {
                                if (!_adjustingGeometry && atYEnd) {
                                    pinnedToBottom = true
                                }
                            }
                            onDraggingVerticallyChanged: {
                                if (!draggingVertically && !_adjustingGeometry) {
                                    pinnedToBottom = atYEnd
                                }
                            }
                            onMovementEnded: {
                                if (!_adjustingGeometry) {
                                    pinnedToBottom = atYEnd
                                }
                            }

                            ScrollBar.vertical: ScrollBar {
                                id: timelineScrollBar
                                policy: ScrollBar.AsNeeded
                                onPositionChanged: {
                                    if (pressed && !timelineListView._adjustingGeometry) {
                                        timelineListView.pinnedToBottom = timelineListView.atYEnd
                                    }
                                }
                            }

                            Keys.onPressed: (event) => {
                                if (event.key === Qt.Key_PageUp || event.key === Qt.Key_Up || event.key === Qt.Key_Home) {
                                    timelineListView.pinnedToBottom = false
                                } else if (event.key === Qt.Key_End) {
                                    timelineListView.scrollToBottom()
                                }
                            }

                            WheelHandler {
                                onWheel: (event) => {
                                    if (event.angleDelta.y > 0) {
                                        timelineListView.pinnedToBottom = false
                                    } else if (event.angleDelta.y < 0 && timelineListView.atYEnd) {
                                        timelineListView.pinnedToBottom = true
                                    }
                                    event.accepted = false
                                }
                            }

                            onCountChanged: {
                                _pinRetryCount = 0
                                Qt.callLater(pinIfSticky)
                            }
                            onHeightChanged: pinIfSticky()
                            onWidthChanged: {
                                _pinRetryCount = 0
                                Qt.callLater(pinIfSticky)
                            }
                            onContentHeightChanged: {
                                _pinRetryCount = 0
                                Qt.callLater(pinIfSticky)
                            }
                            Component.onCompleted: {
                                _lastRoomId = root.appController ? root.appController.selectedRoomId : ""
                                syncTimelineAtBottom()
                                Qt.callLater(scrollToBottom)
                            }

                            Connections {
                                target: timelineListView.model
                                function onModelReset() {
                                    timelineListView._pinRetryCount = 0
                                    Qt.callLater(timelineListView.pinIfSticky)
                                }
                            }

                            Connections {
                                target: root.appController
                                function onSelectedRoomChanged() {
                                    const nextId = root.appController ? root.appController.selectedRoomId : ""
                                    if (nextId !== timelineListView._lastRoomId) {
                                        timelineListView._lastRoomId = nextId
                                        Qt.callLater(timelineListView.scrollToBottom)
                                    }
                                }
                            }

                            delegate: Item {
                                id: msgDelegate
                                function firstReactionPillItem() {
                                    return reactionRepeater.count > 0 ? reactionRepeater.itemAt(0) : null
                                }
                                function readByAnchorItem() {
                                    if (headerDeliveryBtn.visible) return headerDeliveryBtn
                                    if (footerDeliveryBtn.visible) return footerDeliveryBtn
                                    return msgBodyCol
                                }
                                function measuredContentTrailingX() {
                                    let maxBodyW = 0
                                    for (let i = 0; i < bodyBlockRepeater.count; ++i) {
                                        const item = bodyBlockRepeater.itemAt(i)
                                        const w = item ? (item.measuredWidth !== undefined ? item.measuredWidth : item.width) : 0
                                        if (w > maxBodyW) {
                                            maxBodyW = w
                                        }
                                    }
                                    const contentW = Math.max(msgHeaderRow.implicitWidth, maxBodyW)
                                    return ClarityTokens.layout_timelineHorizontalPadding +
                                           ClarityTokens.avatar_message + ClarityTokens.space_s12 + contentW
                                }
                                required property int index
                                required property string messageId
                                required property string senderName
                                required property string senderAvatarMxc
                                required property string senderAvatarMonogram
                                required property int senderAvatarColorIndex
                                required property string senderPresence
                                required property bool isSelf
                                required property string sendState
                                required property bool isReadByPeer
                                required property string timeText
                                required property string bodyPlain
                                required property string displayBodyPlain
                                required property string replyPreviewSender
                                required property string replyPreviewSnippet
                                required property string replyQuoteExcerpt
                                required property string mediaMxcUri
                                required property string mediaFriendlyLabel
                                required property string mediaFilename
                                required property string mediaKind
                                required property string mediaPreviewSource
                                required property int mediaWidth
                                required property int mediaHeight
                                required property double mediaSizeBytes
                                required property double mediaDurationMs
                                required property bool isVoiceNote
                                required property bool isEdited
                                required property bool mentionsMe
                                required property int threadReplyCount
                                required property var reactions
                                required property bool isGroupStart
                                required property bool isGroupEnd
                                required property bool showDateSeparator
                                required property string dateLabel
                                required property bool showUnreadDivider

                                // Clarity "4 · 8 · 16" vertical rhythm & continuous `surfaceOwn` turn panels
                                readonly property real outerTopGap:
                                    (msgDelegate.isGroupStart && msgDelegate.index > 0 &&
                                     !msgDelegate.showDateSeparator && !msgDelegate.showUnreadDivider)
                                    ? ClarityTokens.layout_timelineTurnGapDesktop
                                    : 0
                                readonly property real panelTopPad: msgDelegate.isGroupStart
                                    ? (msgDelegate.isSelf ? ClarityTokens.layout_timelineOwnPanelPaddingDesktop : 0)
                                    : ClarityTokens.layout_timelineBurstGapDesktop
                                readonly property real panelBottomPad: (msgDelegate.isSelf && msgDelegate.isGroupEnd)
                                    ? ClarityTokens.layout_timelineOwnPanelPaddingDesktop
                                    : 0
                                readonly property bool showDeliveryStatus:
                                    msgDelegate.isSelf &&
                                    (msgDelegate.isGroupEnd || msgDelegate.sendState === "sending" || msgDelegate.sendState === "failed")
                                readonly property bool canOpenReadBy:
                                    msgDelegate.isSelf && msgDelegate.sendState === "sent" &&
                                    msgDelegate.isReadByPeer &&
                                    Boolean(root.appController && root.appController.selectedRoomIsGroup)
                                readonly property string deliveryIconUrl:
                                    msgDelegate.sendState === "failed"
                                    ? ClarityIcons.statusAlert
                                    : (msgDelegate.sendState === "sent" && msgDelegate.isReadByPeer
                                       ? ClarityIcons.actionCheckDouble
                                       : ClarityIcons.actionCheck)
                                readonly property color deliveryIconColor:
                                    msgDelegate.sendState === "failed"
                                    ? ClarityTokens.danger
                                    : (msgDelegate.sendState === "sent" && msgDelegate.isReadByPeer
                                       ? ClarityTokens.accent
                                       : ClarityTokens.textSecondary)
                                readonly property var bodyBlocks: {
                                    const shown = msgDelegate.displayBodyPlain.length > 0
                                                  ? msgDelegate.displayBodyPlain
                                                  : msgDelegate.bodyPlain
                                    // Never duplicate attachment filename as caption (Clarity §3.5 / WP-UI1)
                                    if (msgDelegate.mediaKind.length > 0 &&
                                        msgDelegate.mediaFilename.length > 0 &&
                                        shown.trim() === msgDelegate.mediaFilename.trim()) {
                                        return []
                                    }
                                    if (shown.length === 0) return []

                                    const blocks = []
                                    const fenceRe = /```[^\n]*\n([\s\S]*?)```/g
                                    let lastIdx = 0
                                    let m
                                    while ((m = fenceRe.exec(shown)) !== null) {
                                        const before = shown.slice(lastIdx, m.index).trim()
                                        if (before.length > 0) {
                                            const paras = before.split(/\r?\n[ \t]*\r?\n/)
                                            for (let i = 0; i < paras.length; ++i) {
                                                const p = paras[i].trim()
                                                if (p.length > 0) blocks.push({ kind: "text", text: p })
                                            }
                                        }
                                        const codeText = (m[1] || "").replace(/\r?\n$/, "")
                                        if (codeText.length > 0) {
                                            blocks.push({ kind: "code", text: codeText })
                                        }
                                        lastIdx = fenceRe.lastIndex
                                    }
                                    const tail = shown.slice(lastIdx).trim()
                                    if (tail.length > 0) {
                                        const paras = tail.split(/\r?\n[ \t]*\r?\n/)
                                        for (let i = 0; i < paras.length; ++i) {
                                            const p = paras[i].trim()
                                            if (p.length > 0) blocks.push({ kind: "text", text: p })
                                        }
                                    }
                                    if (blocks.length === 0) return []
                                    if (msgDelegate.isEdited) {
                                        if (blocks[blocks.length - 1].kind === "text") {
                                            blocks[blocks.length - 1].text =
                                                blocks[blocks.length - 1].text + " " + ClarityStrings.timelineEdited
                                        } else {
                                            blocks.push({ kind: "text", text: ClarityStrings.timelineEdited })
                                        }
                                    }
                                    return blocks
                                }

                                width: ListView.view.width
                                implicitHeight: msgCol.implicitHeight
                                height: implicitHeight

                                Column {
                                    id: msgCol
                                    width: parent.width

                                    // Date pill with exact 16 px breathing room above (mid-timeline) & below
                                    Item {
                                        visible: msgDelegate.showDateSeparator
                                        width: parent.width
                                        readonly property real topGap: msgDelegate.index > 0
                                            ? ClarityTokens.layout_timelineTurnGapDesktop
                                            : ClarityTokens.space_s8
                                        height: topGap + 22 + ClarityTokens.layout_timelineTurnGapDesktop

                                        Rectangle {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            y: parent.topGap
                                            radius: height / 2
                                            color: ClarityTokens.surfaceRaised
                                            implicitHeight: 22
                                            implicitWidth: dateTxt.implicitWidth + ClarityTokens.space_s16

                                            Text {
                                                id: dateTxt
                                                anchors.centerIn: parent
                                                text: msgDelegate.dateLabel
                                                color: ClarityTokens.textSecondary
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: ClarityTokens.fontWeight_caption
                                            }
                                        }
                                    }

                                    Item {
                                        visible: msgDelegate.showUnreadDivider
                                        width: parent.width
                                        height: ClarityTokens.layout_timelineTurnGapDesktop + 18 + ClarityTokens.layout_timelineTurnGapDesktop

                                        RowLayout {
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            anchors.leftMargin: ClarityTokens.layout_timelineHorizontalPadding
                                            anchors.rightMargin: ClarityTokens.layout_timelineHorizontalPadding
                                            spacing: ClarityTokens.space_s8

                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
                                                color: ClarityTokens.accent
                                            }

                                            Text {
                                                text: ClarityStrings.timelineNewMessages
                                                color: ClarityTokens.accent
                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                font.weight: ClarityTokens.fontWeight_caption
                                            }
                                        }
                                    }

                                    // Turn gap above new turns (`layout_timelineTurnGapDesktop` = 16 px)
                                    Item {
                                        visible: msgDelegate.outerTopGap > 0
                                        width: parent.width
                                        height: msgDelegate.outerTopGap
                                    }

                                    // Interactive message band (`surfaceOwn` panel for own turns; `surfaceCanvas` for peer turns)
                                    Item {
                                        id: rowBand
                                        width: parent.width
                                        implicitHeight: msgDelegate.panelTopPad + rowBody.implicitHeight + msgDelegate.panelBottomPad
                                        height: implicitHeight

                                        // Peer-row mention / hover tint (never extends into outer turn gap)
                                        Rectangle {
                                            visible: !msgDelegate.isSelf
                                            anchors.fill: parent
                                            color: msgDelegate.mentionsMe
                                                   ? Qt.rgba(ClarityTokens.accent.r, ClarityTokens.accent.g, ClarityTokens.accent.b, 0.08)
                                                   : (msgHover.hovered ? ClarityTokens.surfaceHover : "transparent")
                                        }

                                        // Continuous opaque `surfaceOwn` panel wrapping each own turn (zero 1 px seams!)
                                        // Uses symmetric `radius` clipped at interior burst edges (avoids Qt 6.8 asymmetric
                                        // corner shader artifacts across GPU & software llvmpipe renderers).
                                        Item {
                                            id: ownPanelClip
                                            visible: msgDelegate.isSelf
                                            clip: true
                                            x: ClarityTokens.layout_timelineHorizontalPadding - ClarityTokens.layout_timelineOwnPanelBleed
                                            y: 0
                                            width: Math.max(0, parent.width - (ClarityTokens.layout_timelineHorizontalPadding - ClarityTokens.layout_timelineOwnPanelBleed) * 2)
                                            height: parent.height

                                            Rectangle {
                                                id: ownPanelBg
                                                objectName: "ownTurnPanel"
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                anchors.topMargin: msgDelegate.isGroupStart ? 0 : -ClarityTokens.radius_r10
                                                anchors.bottomMargin: msgDelegate.isGroupEnd ? 0 : -ClarityTokens.radius_r10
                                                radius: ClarityTokens.radius_r10
                                                color: ClarityTokens.surfaceOwn
                                                border.width: ClarityTokens.highContrast ? 1 : 0
                                                border.color: ClarityTokens.highContrast ? ClarityTokens.separator : "transparent"
                                            }

                                            Rectangle {
                                                visible: msgHover.hovered
                                                anchors.fill: ownPanelBg
                                                radius: ClarityTokens.radius_r10
                                                color: ClarityTokens.surfaceHover
                                            }
                                        }

                                        HoverHandler {
                                            id: msgHover
                                            onHoveredChanged: {
                                                if (hovered) {
                                                    const pt = rowBand.mapToItem(timelineListView, 0, 0)
                                                    timelineHoverToolbar.requestShow(
                                                        msgDelegate.messageId,
                                                        pt.y,
                                                        rowBand.height,
                                                        msgDelegate.measuredContentTrailingX())
                                                } else {
                                                    timelineHoverToolbar.requestHide(msgDelegate.messageId)
                                                }
                                            }
                                        }

                                        TapHandler {
                                            acceptedButtons: Qt.RightButton
                                            onTapped: {
                                                if (!root.appController) return
                                                const info = root.appController.timeline.messageInfo(msgDelegate.messageId)
                                                if (info && info.messageId) {
                                                    messageMoreMenu.openForMessage(rowBand, info)
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: msgDelegate.mentionsMe
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            width: 2
                                            color: ClarityTokens.accent
                                        }

                                        // Fluid 100% pane width inside 20 px horizontal padding (identical x-alignment on peer & own rows)
                                        Row {
                                            id: rowBody
                                            x: ClarityTokens.layout_timelineHorizontalPadding
                                            y: msgDelegate.panelTopPad
                                            width: Math.max(0, parent.width - ClarityTokens.layout_timelineHorizontalPadding * 2)
                                            spacing: ClarityTokens.space_s12

                                            Item {
                                                width: ClarityTokens.avatar_message
                                                height: msgDelegate.isGroupStart ? ClarityTokens.avatar_message : ClarityTokens.lineHeight_body

                                                ClarityAvatar {
                                                    visible: msgDelegate.isGroupStart
                                                    anchors.top: parent.top
                                                    mxcUri: msgDelegate.senderAvatarMxc
                                                    monogram: msgDelegate.senderAvatarMonogram
                                                    colorIndex: msgDelegate.senderAvatarColorIndex
                                                    size: ClarityTokens.avatar_message
                                                    presence: (root.appController && root.appController.selectedRoomIsGroup && !msgDelegate.isSelf)
                                                              ? msgDelegate.senderPresence : ""
                                                    ringColor: msgDelegate.isSelf ? ClarityTokens.surfaceOwn : ClarityTokens.surfaceCanvas
                                                }

                                                Text {
                                                    visible: !msgDelegate.isGroupStart && msgHover.hovered
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: msgDelegate.timeText
                                                    color: ClarityTokens.textSecondary
                                                    font.pixelSize: ClarityTokens.fontSize_caption
                                                }
                                            }

                                            Column {
                                                id: msgBodyCol
                                                width: Math.max(0, parent.width - ClarityTokens.avatar_message - ClarityTokens.space_s12)
                                                spacing: ClarityTokens.space_s4

                                                Row {
                                                    id: msgHeaderRow
                                                    visible: msgDelegate.isGroupStart
                                                    spacing: ClarityTokens.space_s8

                                                    Text {
                                                        text: msgDelegate.senderName
                                                        color: msgDelegate.isSelf ? ClarityTokens.accent : ClarityTokens.textPrimary
                                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                                    }

                                                    Text {
                                                        anchors.baseline: parent.children[0].baseline
                                                        text: msgDelegate.timeText
                                                        color: ClarityTokens.textSecondary
                                                        font.pixelSize: ClarityTokens.fontSize_caption
                                                    }

                                                    // Delivery/read status on single-message own turns (or sending/failed on first msg of burst)
                                                    Item {
                                                        id: headerDeliveryBtn
                                                        objectName: "messageReadByCheckmark"
                                                        visible: msgDelegate.isGroupStart && msgDelegate.showDeliveryStatus
                                                        anchors.verticalCenter: parent.children[0].verticalCenter
                                                        width: 18
                                                        height: 16
                                                        Accessible.role: msgDelegate.canOpenReadBy ? Accessible.Button : Accessible.StaticText
                                                        Accessible.name: msgDelegate.sendState === "failed"
                                                                         ? "Message failed to send"
                                                                         : (msgDelegate.sendState === "sending"
                                                                            ? "Sending message"
                                                                            : (msgDelegate.isReadByPeer ? "Read" : "Sent"))

                                                        ClarityIcon {
                                                            anchors.centerIn: parent
                                                            iconUrl: msgDelegate.deliveryIconUrl
                                                            size: 13
                                                            color: msgDelegate.deliveryIconColor
                                                            opacity: msgDelegate.sendState === "sending" ? 0.55 : 1.0
                                                        }

                                                        HoverHandler {
                                                            enabled: msgDelegate.canOpenReadBy
                                                            onHoveredChanged: {
                                                                if (hovered) {
                                                                    readByHoverTimer.pendingAnchor = headerDeliveryBtn
                                                                    readByHoverTimer.pendingMessageId = msgDelegate.messageId
                                                                    readByHoverTimer.restart()
                                                                } else {
                                                                    if (readByHoverTimer.pendingMessageId === msgDelegate.messageId) {
                                                                        readByHoverTimer.stop()
                                                                    }
                                                                    readByCloseTimer.restart()
                                                                }
                                                            }
                                                        }

                                                        MouseArea {
                                                            anchors.fill: parent
                                                            enabled: msgDelegate.canOpenReadBy
                                                            cursorShape: msgDelegate.canOpenReadBy ? Qt.PointingHandCursor : Qt.ArrowCursor
                                                            onClicked: {
                                                                readByHoverTimer.stop()
                                                                readByCloseTimer.stop()
                                                                if (root.appController) {
                                                                    const readers = root.appController.listMessageReaders(
                                                                        root.appController.selectedRoomId, msgDelegate.messageId)
                                                                    readByPopover.openForReaders(headerDeliveryBtn, msgDelegate.messageId, readers)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                // Single Unified Telegram-Style Quote & Reply Card (outlined `surfaceCanvas` on BOTH
                                                // peer & own turns so soft fill unambiguously means "mine", per fable Clarity ruling)
                                                Rectangle {
                                                    id: unifiedQuoteCard
                                                    objectName: "unifiedQuoteCard"
                                                    visible: msgDelegate.replyQuoteExcerpt.length > 0 || msgDelegate.replyPreviewSnippet.length > 0
                                                    width: Math.min(parent.width, 520)
                                                    implicitHeight: quoteCardCol.implicitHeight + ClarityTokens.space_s12
                                                    height: implicitHeight
                                                    radius: ClarityTokens.radius_r6
                                                    color: ClarityTokens.surfaceCanvas
                                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                                    border.color: ClarityTokens.separator

                                                    Rectangle {
                                                        anchors.left: parent.left
                                                        anchors.top: parent.top
                                                        anchors.bottom: parent.bottom
                                                        width: 3
                                                        radius: 1.5
                                                        color: ClarityTokens.accent
                                                    }

                                                    Column {
                                                        id: quoteCardCol
                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        anchors.leftMargin: ClarityTokens.space_s12
                                                        anchors.rightMargin: ClarityTokens.space_s12
                                                        spacing: 2

                                                        RowLayout {
                                                            width: parent.width
                                                            spacing: ClarityTokens.space_s8

                                                            Text {
                                                                Layout.fillWidth: true
                                                                text: msgDelegate.replyPreviewSender.length > 0
                                                                      ? msgDelegate.replyPreviewSender
                                                                      : ClarityStrings.headerUnknownPerson
                                                                color: ClarityTokens.accent
                                                                font.pixelSize: ClarityTokens.fontSize_caption
                                                                font.weight: Font.DemiBold
                                                                elide: Text.ElideRight
                                                            }

                                                            Text {
                                                                visible: msgDelegate.replyQuoteExcerpt.length > 0
                                                                text: "\u275E"
                                                                color: ClarityTokens.textSecondary
                                                                font.pixelSize: 13
                                                            }
                                                        }

                                                        Text {
                                                            width: parent.width
                                                            text: msgDelegate.replyQuoteExcerpt.length > 0
                                                                  ? msgDelegate.replyQuoteExcerpt
                                                                  : msgDelegate.replyPreviewSnippet
                                                            color: ClarityTokens.textSecondary
                                                            font.pixelSize: ClarityTokens.fontSize_secondary
                                                            wrapMode: Text.Wrap
                                                            maximumLineCount: 3
                                                            elide: Text.ElideRight
                                                        }
                                                    }
                                                }

                                                // Multi-paragraph & fenced code-block body (`4 px` paragraph gap;
                                                // code blocks flip to `surfaceCanvas` inside own turns and `surfaceRaised` on peer turns)
                                                Column {
                                                    id: msgBodyBlocksCol
                                                    visible: msgDelegate.bodyBlocks.length > 0
                                                    width: parent.width
                                                    spacing: ClarityTokens.layout_timelineParagraphGap

                                                    Repeater {
                                                        id: bodyBlockRepeater
                                                        model: msgDelegate.bodyBlocks

                                                        Item {
                                                            required property var modelData
                                                            readonly property bool isCode: modelData.kind === "code"
                                                            readonly property real measuredWidth: isCode ? codeBlockCard.width : paraText.paintedWidth
                                                            width: msgBodyBlocksCol.width
                                                            implicitHeight: isCode ? codeBlockCard.implicitHeight : paraText.implicitHeight
                                                            height: implicitHeight

                                                            ClarityLinkText {
                                                                id: paraText
                                                                visible: !parent.isCode
                                                                width: parent.width
                                                                plainText: parent.isCode ? "" : parent.modelData.text
                                                                color: ClarityTokens.textPrimary
                                                                font.pixelSize: ClarityTokens.fontSize_body
                                                                lineHeight: ClarityTokens.lineHeight_body
                                                                lineHeightMode: Text.FixedHeight
                                                                onLinkClicked: (url) => {
                                                                    if (root.appController && typeof root.appController.openLink === "function") {
                                                                        root.appController.openLink(url)
                                                                    }
                                                                }
                                                            }

                                                            Rectangle {
                                                                id: codeBlockCard
                                                                objectName: "messageCodeBlockCard"
                                                                visible: parent.isCode
                                                                width: Math.min(parent.width, Math.max(220, codeBlockText.implicitWidth + ClarityTokens.space_s24))
                                                                implicitHeight: codeBlockText.implicitHeight + ClarityTokens.space_s16
                                                                height: implicitHeight
                                                                radius: ClarityTokens.radius_r6
                                                                color: msgDelegate.isSelf ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceRaised
                                                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                                                border.color: ClarityTokens.separator

                                                                Text {
                                                                    id: codeBlockText
                                                                    anchors.left: parent.left
                                                                    anchors.right: parent.right
                                                                    anchors.verticalCenter: parent.verticalCenter
                                                                    anchors.leftMargin: ClarityTokens.space_s12
                                                                    anchors.rightMargin: ClarityTokens.space_s12
                                                                    textFormat: Text.PlainText
                                                                    text: parent.parent.isCode ? parent.parent.modelData.text : ""
                                                                    color: ClarityTokens.textPrimary
                                                                    font.family: Qt.platform.os === "windows" ? "Consolas" : "monospace"
                                                                    font.pixelSize: ClarityTokens.fontSize_mono
                                                                    lineHeight: ClarityTokens.lineHeight_mono
                                                                    lineHeightMode: Text.FixedHeight
                                                                    wrapMode: Text.WrapAnywhere
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                MediaCard {
                                                    visible: msgDelegate.mediaKind.length > 0
                                                    mediaId: msgDelegate.messageId
                                                    mediaKind: msgDelegate.mediaKind
                                                    cornerBackgroundColor: msgDelegate.isSelf ? ClarityTokens.surfaceOwn : ClarityTokens.surfaceCanvas
                                                    cardSurfaceColor: msgDelegate.isSelf ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceRaised
                                                    mediaSource: msgDelegate.mediaMxcUri.length > 0
                                                                 ? ("image://alkemio-media/" + encodeURIComponent(msgDelegate.mediaMxcUri))
                                                                 : msgDelegate.mediaPreviewSource
                                                    previewSource: msgDelegate.mediaPreviewSource
                                                    filename: msgDelegate.mediaFilename
                                                    friendlyLabel: msgDelegate.mediaFriendlyLabel
                                                    isVoiceNote: msgDelegate.isVoiceNote
                                                    mediaWidth: msgDelegate.mediaWidth
                                                    mediaHeight: msgDelegate.mediaHeight
                                                    sizeBytes: msgDelegate.mediaSizeBytes
                                                    durationMs: msgDelegate.mediaDurationMs
                                                    onOpenLightboxRequested: {
                                                        root.openLightboxRequested([{
                                                            mediaKind: msgDelegate.mediaKind,
                                                            source: msgDelegate.mediaPreviewSource,
                                                            width: msgDelegate.mediaWidth,
                                                            height: msgDelegate.mediaHeight,
                                                            senderName: msgDelegate.senderName,
                                                            senderMonogram: msgDelegate.senderAvatarMonogram,
                                                            senderColorIndex: msgDelegate.senderAvatarColorIndex,
                                                            dateText: msgDelegate.timeText,
                                                            caption: msgDelegate.bodyPlain
                                                        }], 0)
                                                    }
                                                }

                                                // Delivery/read status on continuation burst-end own rows (or sending/failed mid-burst)
                                                Row {
                                                    visible: !msgDelegate.isGroupStart && msgDelegate.showDeliveryStatus
                                                    spacing: ClarityTokens.space_s4
                                                    height: 16

                                                    Item {
                                                        id: footerDeliveryBtn
                                                        objectName: "messageReadByCheckmarkFooter"
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        width: 18
                                                        height: 16
                                                        Accessible.role: msgDelegate.canOpenReadBy ? Accessible.Button : Accessible.StaticText
                                                        Accessible.name: msgDelegate.sendState === "failed"
                                                                         ? "Message failed to send"
                                                                         : (msgDelegate.sendState === "sending"
                                                                            ? "Sending message"
                                                                            : (msgDelegate.isReadByPeer ? "Read" : "Sent"))

                                                        ClarityIcon {
                                                            anchors.centerIn: parent
                                                            iconUrl: msgDelegate.deliveryIconUrl
                                                            size: 13
                                                            color: msgDelegate.deliveryIconColor
                                                            opacity: msgDelegate.sendState === "sending" ? 0.55 : 1.0
                                                        }

                                                        HoverHandler {
                                                            enabled: msgDelegate.canOpenReadBy
                                                            onHoveredChanged: {
                                                                if (hovered) {
                                                                    readByHoverTimer.pendingAnchor = footerDeliveryBtn
                                                                    readByHoverTimer.pendingMessageId = msgDelegate.messageId
                                                                    readByHoverTimer.restart()
                                                                } else {
                                                                    if (readByHoverTimer.pendingMessageId === msgDelegate.messageId) {
                                                                        readByHoverTimer.stop()
                                                                    }
                                                                    readByCloseTimer.restart()
                                                                }
                                                            }
                                                        }

                                                        MouseArea {
                                                            anchors.fill: parent
                                                            enabled: msgDelegate.canOpenReadBy
                                                            cursorShape: msgDelegate.canOpenReadBy ? Qt.PointingHandCursor : Qt.ArrowCursor
                                                            onClicked: {
                                                                readByHoverTimer.stop()
                                                                readByCloseTimer.stop()
                                                                if (root.appController) {
                                                                    const readers = root.appController.listMessageReaders(
                                                                        root.appController.selectedRoomId, msgDelegate.messageId)
                                                                    readByPopover.openForReaders(footerDeliveryBtn, msgDelegate.messageId, readers)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                Flow {
                                                    visible: msgDelegate.reactions && msgDelegate.reactions.length > 0
                                                    width: parent.width
                                                    spacing: ClarityTokens.space_s4

                                                    Repeater {
                                                        id: reactionRepeater
                                                        model: msgDelegate.reactions

                                                        ClarityPill {
                                                            id: reactionPillBtn
                                                            emoji: modelData.key
                                                            badgeCount: modelData.count
                                                            ownReaction: modelData.reactedByMe
                                                            onClicked: {
                                                                if (root.appController) {
                                                                    root.appController.toggleReaction(msgDelegate.messageId, modelData.key)
                                                                }
                                                            }

                                                            TapHandler {
                                                                acceptedButtons: Qt.RightButton
                                                                onTapped: {
                                                                    const allItems = []
                                                                    const rxList = msgDelegate.reactions || []
                                                                    for (let i = 0; i < rxList.length; ++i) {
                                                                        const names = rxList[i].sampleNames || []
                                                                        for (let j = 0; j < names.length; ++j) {
                                                                            allItems.push({
                                                                                emoji: rxList[i].key,
                                                                                displayName: names[j],
                                                                                isSelf: names[j] === "You",
                                                                                monogram: names[j].slice(0, 2).toUpperCase(),
                                                                                colorIndex: (i + j) % 8
                                                                            })
                                                                        }
                                                                    }
                                                                    reactorFlyout.openForPill(reactionPillBtn, allItems, modelData.key)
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

                        HoverToolbar {
                            id: timelineHoverToolbar
                            quickEmojis: {
                                const list = root.appController ? root.appController.topReactionEmojis : []
                                return list && list.length > 0
                                    ? list.slice(0, 3)
                                    : ["\uD83D\uDC4D", "\u2764\uFE0F", "\uD83D\uDE02"]
                            }
                            onReactionPicked: (messageId, emoji) => {
                                if (root.appController) root.appController.toggleReaction(messageId, emoji)
                            }
                            onAddReactionRequested: (messageId, anchorItem) => {
                                reactionEmojiPicker.targetMessageId = messageId
                                reactionEmojiPicker.openPicker(anchorItem)
                            }
                            onReplyRequested: (messageId) => {
                                if (!root.appController) return
                                const info = root.appController.timeline.messageInfo(messageId)
                                if (info && info.messageId) {
                                    root.appController.startReply(info.messageId, info.senderName || "", info.bodyPlain || "")
                                    mainComposer.focusInput()
                                }
                            }
                            onThreadRequested: (messageId) => {
                                if (root.appController) root.appController.openThread(messageId)
                            }
                            onMoreRequested: (messageId, anchorItem) => {
                                if (!root.appController) return
                                const info = root.appController.timeline.messageInfo(messageId)
                                if (info && info.messageId) {
                                    messageMoreMenu.openForMessage(anchorItem, info)
                                }
                            }
                        }

                        ReactorFlyout {
                            id: reactorFlyout
                        }

                        // Anchored Group "Read by" popover (opened by ✓✓ click, 300ms hover, or right-click "N Seen")
                        ReadByPopover {
                            id: readByPopover
                            objectName: "timelineReadByPopover"
                        }

                        Timer {
                            id: readByHoverTimer
                            interval: 300
                            repeat: false
                            property var pendingAnchor: null
                            property string pendingMessageId: ""
                            onTriggered: {
                                if (!pendingAnchor || pendingMessageId.length === 0 || !root.appController) return
                                const readers = root.appController.listMessageReaders(
                                    root.appController.selectedRoomId, pendingMessageId)
                                readByPopover.openForReaders(pendingAnchor, pendingMessageId, readers)
                            }
                        }

                        Timer {
                            id: readByCloseTimer
                            interval: 220
                            repeat: false
                            onTriggered: {
                                if (readByPopover.visible && !readByPopover.pointerInside) {
                                    readByPopover.close()
                                }
                            }
                        }

                        // Right-click & "More" message context menu with zero-travel quick-reaction strip + "✓✓ N Seen"
                        ClarityFlyout {
                            id: messageMoreMenu
                            width: 260
                            property var targetInfo: ({})
                            property var targetReaders: []
                            property var targetAnchorItem: null

                            function openForMessage(anchorItem, info) {
                                targetInfo = info || {}
                                targetAnchorItem = anchorItem
                                if (root.appController && targetInfo.isSelf && root.appController.selectedRoomIsGroup && targetInfo.messageId) {
                                    targetReaders = root.appController.listMessageReaders(
                                        root.appController.selectedRoomId, targetInfo.messageId)
                                } else {
                                    targetReaders = []
                                }
                                // Compute deterministic popup height before `openAnchoredTo(...)` so
                                // `ClarityFlyout` flips cleanly above near-bottom messages without clipping.
                                const hasReaders = targetReaders.length > 0
                                const canEdit = Boolean(targetInfo.isSelf)
                                height = (ClarityTokens.space_s12 * 2) +
                                         (hasReaders ? 43 : 0) +
                                         39 +
                                         32 +
                                         (canEdit ? 36 : 0)
                                openAnchoredTo(anchorItem)
                            }

                            ColumnLayout {
                                width: parent.width
                                spacing: ClarityTokens.space_s4

                                // Top Telegram-style "✓✓ N Seen" row with up to 3 overlapping 18 px mini-avatars
                                Rectangle {
                                    objectName: "contextMenuSeenByRow"
                                    visible: messageMoreMenu.targetReaders.length > 0
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 34
                                    radius: ClarityTokens.radius_r6
                                    color: seenRowArea.containsMouse ? ClarityTokens.surfaceHover : "transparent"

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: ClarityTokens.space_s8
                                        anchors.rightMargin: ClarityTokens.space_s8
                                        spacing: ClarityTokens.space_s8

                                        ClarityIcon {
                                            iconUrl: ClarityIcons.actionCheckDouble
                                            size: 14
                                            color: ClarityTokens.accent
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: ClarityStrings.format(ClarityStrings.timelineSeenByCount, {
                                                count: messageMoreMenu.targetReaders.length
                                            })
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                                            font.weight: Font.Medium
                                            elide: Text.ElideRight
                                        }

                                        Row {
                                            spacing: 2
                                            Repeater {
                                                model: messageMoreMenu.targetReaders.slice(0, 3)
                                                ClarityAvatar {
                                                    required property var modelData
                                                    size: 20
                                                    mxcUri: modelData.avatarMxc || ""
                                                    monogram: modelData.avatarMonogram || "?"
                                                    colorIndex: modelData.avatarColorIndex !== undefined ? modelData.avatarColorIndex : 0
                                                    ringColor: ClarityTokens.surfaceOverlay
                                                }
                                            }
                                        }
                                    }

                                    MouseArea {
                                        id: seenRowArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            const anchor = messageMoreMenu.targetAnchorItem || timelineListView
                                            const mid = messageMoreMenu.targetInfo.messageId || ""
                                            const readers = messageMoreMenu.targetReaders
                                            messageMoreMenu.close()
                                            readByPopover.openForReaders(anchor, mid, readers)
                                        }
                                    }
                                }

                                Rectangle {
                                    visible: messageMoreMenu.targetReaders.length > 0
                                    Layout.fillWidth: true
                                    height: Clarity.hairline(Screen.devicePixelRatio)
                                    color: ClarityTokens.separator
                                }

                                // Zero-travel quick-reaction strip at top of message context menu
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s2

                                    Repeater {
                                        model: {
                                            const list = root.appController ? root.appController.topReactionEmojis : []
                                            return list && list.length > 0
                                                ? list.slice(0, 6)
                                                : ["\uD83D\uDC4D", "\u2764\uFE0F", "\uD83D\uDE02", "\uD83C\uDF89", "\uD83D\uDC40", "\uD83D\uDD25"]
                                        }

                                        ClarityButton {
                                            required property string modelData
                                            variant: "icon"
                                            isEmoji: true
                                            implicitWidth: 30
                                            implicitHeight: 30
                                            text: modelData
                                            accessibleLabel: ClarityStrings.timelineReactionsAdd + " " + modelData
                                            onClicked: {
                                                if (root.appController && messageMoreMenu.targetInfo.messageId) {
                                                    root.appController.toggleReaction(messageMoreMenu.targetInfo.messageId, modelData)
                                                }
                                                messageMoreMenu.close()
                                            }
                                        }
                                    }

                                    ClarityButton {
                                        id: moreMenuEmojiBtn
                                        variant: "icon"
                                        implicitWidth: 30
                                        implicitHeight: 30
                                        iconSource: ClarityIcons.actionPlus
                                        accessibleLabel: ClarityStrings.a11yChooseEmoji
                                        onClicked: {
                                            const mid = messageMoreMenu.targetInfo.messageId || ""
                                            messageMoreMenu.close()
                                            if (mid.length > 0) {
                                                reactionEmojiPicker.targetMessageId = mid
                                                reactionEmojiPicker.openPicker(timelineListView)
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    height: Clarity.hairline(Screen.devicePixelRatio)
                                    color: ClarityTokens.separator
                                }

                                ClarityButton {
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    alignLeft: true
                                    implicitHeight: 32
                                    iconSource: ClarityIcons.messageReply
                                    text: ClarityStrings.timelineReply
                                    onClicked: {
                                        messageMoreMenu.close()
                                        if (root.appController && messageMoreMenu.targetInfo.messageId) {
                                            root.appController.startReply(
                                                messageMoreMenu.targetInfo.messageId,
                                                messageMoreMenu.targetInfo.senderName || "",
                                                messageMoreMenu.targetInfo.bodyPlain || "")
                                            mainComposer.focusInput()
                                        }
                                    }
                                }

                                ClarityButton {
                                    visible: Boolean(messageMoreMenu.targetInfo.isSelf)
                                    Layout.fillWidth: true
                                    variant: "ghost"
                                    alignLeft: true
                                    implicitHeight: 32
                                    iconSource: ClarityIcons.messageEdit
                                    text: ClarityStrings.timelineEditMessage
                                    onClicked: {
                                        messageMoreMenu.close()
                                        if (root.appController && messageMoreMenu.targetInfo.messageId) {
                                            root.appController.startEdit(
                                                messageMoreMenu.targetInfo.messageId,
                                                messageMoreMenu.targetInfo.bodyPlain || "")
                                            mainComposer.focusInput()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Unified ComposerBar (Clarity §3.8: reply/edit strip, attachments, @mentions)
                    ComposerBar {
                        id: mainComposer
                        Layout.fillWidth: true
                        appController: root.appController
                        placeholderText: root.appController && root.appController.selectedRoomTitle.length > 0
                                         ? ClarityStrings.format(ClarityStrings.composerPlaceholderChat, { name: root.appController.selectedRoomTitle })
                                         : ClarityStrings.composerPlaceholderChat
                    }
                }
            }

            // 3b. Docked Call Stage in Col 2 (beside Col 1 Chat List, with optional Col 3 In-Call Chat)
            CallStage {
                id: callStageOverlay
                objectName: "callStageOverlay"
                visible: root.isDockedCallStage
                SplitView.fillWidth: true
                SplitView.minimumWidth: 420
                SplitView.fillHeight: true
                appController: root.appController
                isUndocked: false
                onOpenScreenSharePickerRequested: screenSharePicker.openPicker()
            }

            // 4. Optional Collapsible Trailing Inspector (Contact Info / Group Info OR Rich Thread OR Docked In-Call Chat)
            ChatInfoInspector {
                visible: !root.isDockedCallStage && root.inspectorOpen && (!root.appController || root.appController.inspectorMode !== "thread")
                SplitView.minimumWidth: ClarityTokens.layout_inspectorMinWidth
                SplitView.preferredWidth: ClarityTokens.layout_inspectorDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_inspectorMaxWidth
                SplitView.fillHeight: true
                appController: root.appController
                onOpenNewFolderRequested: (rid) => folderEditorDialog.openCreate(rid)
                onSearchInChatRequested: if (root.appController) root.appController.inspectorMode = "search"
                onOpenLightboxRequested: (items, idx) => root.openLightboxRequested(items, idx)
                onJumpToMessageRequested: (msgId) => {
                    if (!root.appController || !msgId || msgId.length === 0) return
                    const idx = root.appController.timeline.indexOfMessage(msgId)
                    if (idx >= 0) {
                        timelineListView.pinnedToBottom = false
                        timelineListView.positionViewAtIndex(idx, ListView.Center)
                    }
                }
            }

            ThreadInspector {
                objectName: "threadInspectorPane"
                visible: !root.isDockedCallStage && Boolean(root.appController && root.appController.inspectorMode === "thread")
                SplitView.minimumWidth: ClarityTokens.layout_inspectorMinWidth
                SplitView.preferredWidth: ClarityTokens.layout_inspectorDefaultWidth
                SplitView.maximumWidth: ClarityTokens.layout_inspectorMaxWidth
                SplitView.fillHeight: true
                appController: root.appController
                onOpenLightboxRequested: (items, idx) => root.openLightboxRequested(items, idx)
            }

            InCallChatPane {
                id: dockedInCallChatPane
                objectName: "dockedInCallChatPane"
                visible: root.isDockedCallStage && Boolean(root.appController && root.appController.callChatVisible)
                SplitView.minimumWidth: 280
                SplitView.preferredWidth: 340
                SplitView.maximumWidth: 440
                SplitView.fillHeight: true
                appController: root.appController
                isUndocked: false
            }
        }
    }

    // Floating top-right Incoming Call Card
    IncomingCallCard {
        id: incomingCallCard
        objectName: "incomingCallCard"
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: ClarityTokens.space_s16
        anchors.rightMargin: ClarityTokens.space_s16
        appController: root.appController
    }

    // 2-Step Capability-Flagged Screen Share Picker Dialog
    ScreenSharePickerDialog {
        id: screenSharePicker
        objectName: "screenSharePickerDialog"
        appController: root.appController
    }

    // Full 2,295-emoji Rust Catalog picker for message reactions
    EmojiPickerPopover {
        id: reactionEmojiPicker
        property string targetMessageId: ""
        appController: root.appController
        onEmojiSelected: (emoji) => {
            if (root.appController && targetMessageId.length > 0 && emoji.length > 0) {
                root.appController.toggleReaction(targetMessageId, emoji)
            }
        }
    }

    // Right-click Chat Row -> "Add to Folder" context menu (Clarity §6.5)
    ClarityFlyout {
        id: chatRowContextMenu
        width: 230

        property string targetRoomId: ""
        property var targetFolderIds: []
        property var customFolders: []

        function openForRoom(anchorItem, roomId, folderIds) {
            targetRoomId = roomId
            targetFolderIds = folderIds || []
            customFolders = root.appController ? root.appController.folders.customFoldersList() : []
            openAnchoredTo(anchorItem)
        }

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s4

            Text {
                Layout.fillWidth: true
                Layout.leftMargin: ClarityTokens.space_s4
                text: ClarityStrings.foldersAddToFolder
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: ClarityTokens.fontWeight_caption
            }

            Repeater {
                model: chatRowContextMenu.customFolders

                ClarityButton {
                    required property var modelData
                    readonly property bool isMember: chatRowContextMenu.targetFolderIds.indexOf(modelData.folderId) >= 0

                    Layout.fillWidth: true
                    variant: "ghost"
                    implicitHeight: 32
                    active: isMember
                    iconSource: isMember ? ClarityIcons.actionCheck : ClarityIcons.actionFolder
                    text: (modelData.iconEmoji && modelData.iconEmoji.length > 0 ? (modelData.iconEmoji + " ") : "") + modelData.title
                    onClicked: {
                        if (root.appController) {
                            root.appController.toggleRoomInFolder(modelData.folderId, chatRowContextMenu.targetRoomId, !isMember)
                        }
                        chatRowContextMenu.close()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.actionFolderPlus
                text: ClarityStrings.foldersNewFolder
                onClicked: {
                    const rid = chatRowContextMenu.targetRoomId
                    chatRowContextMenu.close()
                    folderEditorDialog.openCreate(rid)
                }
            }
        }
    }

    // In-window Create / Edit Custom Folder Dialog (Clarity §6.4)
    FolderEditorDialog {
        id: folderEditorDialog
        appController: root.appController
    }

    // In-window Own Profile Editor & Avatar Upload/Remove Dialog (Slice 5 / WP-UI5)
    ProfileEditorDialog {
        id: profileEditorDialog
        objectName: "profileEditorDialog"
        appController: root.appController
    }
}
