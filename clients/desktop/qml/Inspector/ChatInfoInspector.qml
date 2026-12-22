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
    signal openLightboxRequested(var items, int startIndex)
    signal jumpToMessageRequested(string messageId)

    readonly property bool isGroup: appController ? appController.selectedRoomIsGroup : false
    readonly property bool isAi: appController ? appController.selectedRoomIsAi : false
    readonly property var profile: appController ? appController.selectedContactProfile : ({})
    readonly property string sharedTab: (appController && appController.sharedContentTab) ? appController.sharedContentTab : ""
    readonly property bool showingSharedView: sharedTab.length > 0
    readonly property int mediaCount: (appController && appController.sharedMediaCount !== undefined) ? appController.sharedMediaCount : 0
    readonly property int filesCount: (appController && appController.sharedFilesCount !== undefined) ? appController.sharedFilesCount : 0
    readonly property int linksCount: (appController && appController.sharedLinksCount !== undefined) ? appController.sharedLinksCount : 0
    readonly property var customFolders: (appController && appController.folders && typeof appController.folders.customFoldersList === "function")
                                         ? appController.folders.customFoldersList()
                                         : []
    readonly property var roomFolderIds: appController ? appController.selectedRoomFolderIds : []

    function sharedPillLabel(baseLabel, count) {
        return count > 0 ? (baseLabel + " · " + count) : baseLabel
    }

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
                anchors.leftMargin: root.showingSharedView ? ClarityTokens.space_s8 : ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s4

                ClarityButton {
                    objectName: "sharedBackButton"
                    visible: root.showingSharedView
                    variant: "icon"
                    iconSource: ClarityIcons.actionChevronLeft
                    accessibleLabel: ClarityStrings.inspectorChatInfo
                    onClicked: if (root.appController) root.appController.closeSharedContentTab()
                }

                Text {
                    objectName: "inspectorHeaderTitle"
                    Layout.fillWidth: true
                    text: {
                        if (root.showingSharedView) {
                            return ClarityStrings.inspectorShared
                        }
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

        // =========================================================================
        // PAGED SHARED CONTENT VIEW (Media 3-col Grid | Files | Links, Slice 5)
        // =========================================================================
        ColumnLayout {
            objectName: "sharedContentPane"
            visible: root.showingSharedView
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Tab Strip: Media | Files | Links with live counts
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 48

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s4

                    ClarityPill {
                        objectName: "sharedTabMediaPill"
                        text: root.sharedPillLabel(ClarityStrings.inspectorSharedMedia, root.mediaCount)
                        selected: root.sharedTab === "media"
                        onClicked: if (root.appController) root.appController.openSharedContentTab("media")
                    }
                    ClarityPill {
                        objectName: "sharedTabFilesPill"
                        text: root.sharedPillLabel(ClarityStrings.inspectorSharedFiles, root.filesCount)
                        selected: root.sharedTab === "files"
                        onClicked: if (root.appController) root.appController.openSharedContentTab("files")
                    }
                    ClarityPill {
                        objectName: "sharedTabLinksPill"
                        text: root.sharedPillLabel(ClarityStrings.inspectorSharedLinks, root.linksCount)
                        selected: root.sharedTab === "links"
                        onClicked: if (root.appController) root.appController.openSharedContentTab("links")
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

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentWidth: width
                contentHeight: sharedScrollCol.implicitHeight + ClarityTokens.space_s24
                clip: true

                ColumnLayout {
                    id: sharedScrollCol
                    width: parent.width - ClarityTokens.space_s24
                    x: ClarityTokens.space_s12
                    y: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s12

                    // 1. MEDIA TAB — 3-column square thumbnail grid (click -> Lightbox)
                    Grid {
                        id: sharedMediaGrid
                        objectName: "sharedMediaGrid"
                        visible: root.sharedTab === "media" &&
                                 Boolean(root.appController && root.appController.sharedContent && root.appController.sharedContent.count > 0)
                        Layout.fillWidth: true
                        columns: 3
                        columnSpacing: 6
                        rowSpacing: 6

                        readonly property real tileSize: Math.max(60, Math.floor((width - 12) / 3))

                        Repeater {
                            model: (root.sharedTab === "media" && root.appController) ? root.appController.sharedContent : null

                            Item {
                                required property int index
                                required property string mxcUri
                                required property string mediaKind
                                required property string durationText
                                required property string filename

                                width: sharedMediaGrid.tileSize
                                height: sharedMediaGrid.tileSize

                                Rectangle {
                                    anchors.fill: parent
                                    radius: ClarityTokens.radius_r6
                                    color: ClarityTokens.surfaceRaised
                                }

                                Image {
                                    id: gridThumb
                                    anchors.fill: parent
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    smooth: true
                                    source: mxcUri.length > 0
                                            ? ("image://alkemio-media/" + encodeURIComponent(mxcUri))
                                            : ""
                                    sourceSize.width: Math.round(width * Screen.devicePixelRatio)
                                    sourceSize.height: Math.round(height * Screen.devicePixelRatio)
                                }

                                // Fallback icon while loading or if uncached
                                ClarityIcon {
                                    visible: gridThumb.status !== Image.Ready
                                    anchors.centerIn: parent
                                    iconUrl: mediaKind === "video" ? ClarityIcons.composerVideo : ClarityIcons.composerImage
                                    size: 20
                                    color: ClarityTokens.textTertiary
                                }

                                // Anti-aliased rounded corner mask (llvmpipe-safe)
                                Canvas {
                                    id: tileMask
                                    anchors.fill: parent
                                    antialiasing: true
                                    renderStrategy: Canvas.Cooperative
                                    onWidthChanged: requestPaint()
                                    onHeightChanged: requestPaint()
                                    Connections {
                                        target: ClarityTokens
                                        function onDarkChanged() { tileMask.requestPaint() }
                                    }
                                    onPaint: {
                                        const ctx = getContext("2d")
                                        ctx.reset()
                                        const w = width
                                        const h = height
                                        const r = ClarityTokens.radius_r6
                                        ctx.fillStyle = ClarityTokens.surfaceSidebar
                                        ctx.beginPath()
                                        ctx.moveTo(0, 0)
                                        ctx.lineTo(w, 0)
                                        ctx.lineTo(w, h)
                                        ctx.lineTo(0, h)
                                        ctx.closePath()
                                        // Inner rounded rect CCW
                                        ctx.moveTo(r, 0)
                                        ctx.arcTo(0, 0, 0, r, r)
                                        ctx.lineTo(0, h - r)
                                        ctx.arcTo(0, h, r, h, r)
                                        ctx.lineTo(w - r, h)
                                        ctx.arcTo(w, h, w, h - r, r)
                                        ctx.lineTo(w, r)
                                        ctx.arcTo(w, 0, w - r, 0, r)
                                        ctx.closePath()
                                        ctx.fill("evenodd")
                                    }
                                }

                                // Video play + duration pill overlay
                                Rectangle {
                                    visible: mediaKind === "video"
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.margins: 4
                                    height: 18
                                    width: vidRow.implicitWidth + 10
                                    radius: 9
                                    color: Qt.rgba(0, 0, 0, 0.68)

                                    Row {
                                        id: vidRow
                                        anchors.centerIn: parent
                                        spacing: 3

                                        ClarityIcon {
                                            anchors.verticalCenter: parent.verticalCenter
                                            iconUrl: ClarityIcons.mediaPlay
                                            size: 9
                                            color: "#FFFFFF"
                                        }

                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: durationText.length > 0
                                            text: durationText
                                            color: "#FFFFFF"
                                            font.pixelSize: 10
                                            font.weight: Font.DemiBold
                                        }
                                    }
                                }

                                // Hover outline
                                Rectangle {
                                    anchors.fill: parent
                                    radius: ClarityTokens.radius_r6
                                    color: "transparent"
                                    border.width: tileMouse.containsMouse ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: tileMouse.containsMouse ? ClarityTokens.accent : ClarityTokens.separator
                                }

                                MouseArea {
                                    id: tileMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (root.appController && root.appController.sharedContent) {
                                            root.openLightboxRequested(
                                                root.appController.sharedContent.mediaLightboxItems(),
                                                index)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 2. FILES TAB — Files & voice notes list (click -> open/save)
                    ColumnLayout {
                        objectName: "sharedFilesList"
                        visible: root.sharedTab === "files" &&
                                 Boolean(root.appController && root.appController.sharedContent && root.appController.sharedContent.count > 0)
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s8

                        Repeater {
                            model: (root.sharedTab === "files" && root.appController) ? root.appController.sharedContent : null

                            Rectangle {
                                required property string filename
                                required property string mxcUri
                                required property string fileSizeText
                                required property string durationText
                                required property bool isVoiceNote
                                required property string senderName
                                required property string timeText

                                Layout.fillWidth: true
                                implicitHeight: fileRow.implicitHeight + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_r10
                                color: fileMouse.containsMouse ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.separator

                                RowLayout {
                                    id: fileRow
                                    anchors.fill: parent
                                    anchors.margins: ClarityTokens.space_s8
                                    spacing: ClarityTokens.space_s8

                                    Rectangle {
                                        Layout.preferredWidth: 34
                                        Layout.preferredHeight: 34
                                        radius: ClarityTokens.radius_r6
                                        color: ClarityTokens.surfaceSelected

                                        ClarityIcon {
                                            anchors.centerIn: parent
                                            iconUrl: isVoiceNote ? ClarityIcons.composerMic : ClarityIcons.composerFile
                                            size: 16
                                            color: ClarityTokens.accent
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            Layout.fillWidth: true
                                            text: filename.length > 0 ? filename : (isVoiceNote ? ClarityStrings.mediaVoiceMessage : ClarityStrings.composerAttachFile)
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                                            font.weight: Font.Medium
                                            elide: Text.ElideMiddle
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: {
                                                const parts = []
                                                if (fileSizeText.length > 0) parts.push(fileSizeText)
                                                if (durationText.length > 0) parts.push(durationText)
                                                if (senderName.length > 0) parts.push(senderName)
                                                if (timeText.length > 0) parts.push(timeText)
                                                return parts.join(" · ")
                                            }
                                            color: ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            elide: Text.ElideRight
                                        }
                                    }

                                    ClarityIcon {
                                        iconUrl: ClarityIcons.mediaDownload
                                        size: 15
                                        color: ClarityTokens.textTertiary
                                    }
                                }

                                MouseArea {
                                    id: fileMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.appController) root.appController.openSharedFile(mxcUri, filename)
                                }
                            }
                        }
                    }

                    // 3. LINKS TAB — Shared links list (click -> QDesktopServices::openUrl)
                    ColumnLayout {
                        objectName: "sharedLinksList"
                        visible: root.sharedTab === "links" &&
                                 Boolean(root.appController && root.appController.sharedContent && root.appController.sharedContent.count > 0)
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s8

                        Repeater {
                            model: (root.sharedTab === "links" && root.appController) ? root.appController.sharedContent : null

                            Rectangle {
                                required property string messageId
                                required property string url
                                required property string urlDomain
                                required property string textSnippet
                                required property string senderName
                                required property string timeText

                                Layout.fillWidth: true
                                implicitHeight: linkRow.implicitHeight + ClarityTokens.space_s16
                                radius: ClarityTokens.radius_r10
                                color: linkMouse.containsMouse ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.separator

                                RowLayout {
                                    id: linkRow
                                    anchors.fill: parent
                                    anchors.margins: ClarityTokens.space_s8
                                    spacing: ClarityTokens.space_s8

                                    Rectangle {
                                        Layout.preferredWidth: 34
                                        Layout.preferredHeight: 34
                                        Layout.alignment: Qt.AlignTop
                                        radius: ClarityTokens.radius_r6
                                        color: ClarityTokens.surfaceSelected

                                        ClarityIcon {
                                            anchors.centerIn: parent
                                            iconUrl: ClarityIcons.messageLink
                                            size: 16
                                            color: ClarityTokens.accent
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            Layout.fillWidth: true
                                            text: urlDomain.length > 0 ? urlDomain : url
                                            color: ClarityTokens.textPrimary
                                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                                            font.weight: Font.DemiBold
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: url
                                            color: ClarityTokens.accent
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            visible: textSnippet.length > 0
                                            Layout.fillWidth: true
                                            text: textSnippet
                                            color: ClarityTokens.textSecondary
                                            font.pixelSize: ClarityTokens.fontSize_caption
                                            maximumLineCount: 2
                                            wrapMode: Text.Wrap
                                            elide: Text.ElideRight
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: senderName.length > 0 && timeText.length > 0
                                                  ? (senderName + " · " + timeText)
                                                  : (senderName + timeText)
                                            color: ClarityTokens.textTertiary
                                            font.pixelSize: 11
                                            elide: Text.ElideRight
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.alignment: Qt.AlignTop
                                        spacing: 2

                                        ClarityButton {
                                            variant: "icon"
                                            implicitWidth: 26
                                            implicitHeight: 26
                                            cornerRadius: ClarityTokens.radius_r6
                                            iconSource: ClarityIcons.messageExternalLink
                                            accessibleLabel: ClarityStrings.feedOpenInBrowser
                                            onClicked: if (root.appController) root.appController.openExternalUrl(url)
                                        }

                                        ClarityButton {
                                            objectName: "sharedLinkJumpButton"
                                            variant: "icon"
                                            implicitWidth: 26
                                            implicitHeight: 26
                                            cornerRadius: ClarityTokens.radius_r6
                                            iconSource: ClarityIcons.messageJumpBottom
                                            accessibleLabel: ClarityStrings.mediaShowInChat
                                            onClicked: root.jumpToMessageRequested(messageId)
                                        }
                                    }
                                }

                                MouseArea {
                                    id: linkMouse
                                    anchors.fill: parent
                                    z: -1
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.appController) root.appController.openExternalUrl(url)
                                }
                            }
                        }
                    }

                    // Clean empty state when tab has zero items
                    ColumnLayout {
                        visible: Boolean(root.appController && root.appController.sharedContent &&
                                         root.appController.sharedContent.count === 0 &&
                                         !root.appController.sharedContent.loading)
                        Layout.fillWidth: true
                        Layout.topMargin: ClarityTokens.space_s32
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            Layout.alignment: Qt.AlignHCenter
                            iconUrl: root.sharedTab === "files"
                                     ? ClarityIcons.composerFile
                                     : (root.sharedTab === "links" ? ClarityIcons.messageLink : ClarityIcons.composerImage)
                            size: 28
                            color: ClarityTokens.textTertiary
                        }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                            text: root.sharedTab === "files"
                                  ? ClarityStrings.inspectorSharedEmptyFiles
                                  : (root.sharedTab === "links"
                                     ? ClarityStrings.inspectorSharedEmptyLinks
                                     : ClarityStrings.inspectorSharedEmptyMedia)
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                        }
                    }

                    // Load more pagination button
                    ClarityButton {
                        objectName: "sharedLoadMoreButton"
                        visible: Boolean(root.appController && root.appController.sharedContent &&
                                         root.appController.sharedContent.hasMore)
                        Layout.fillWidth: true
                        variant: "secondary"
                        implicitHeight: 34
                        enabled: !Boolean(root.appController && root.appController.sharedContent &&
                                          root.appController.sharedContent.loading)
                        text: ClarityStrings.feedLoadMore
                        onClicked: if (root.appController) root.appController.loadMoreSharedContent()
                    }
                }
            }
        }

        // Scrollable Inspector Overview Body (hidden while viewing Shared Content tab)
        Flickable {
            visible: !root.showingSharedView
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
                        presence: (!root.isGroup && !root.isAi && root.appController)
                                  ? (root.appController.selectedRoomPresence !== undefined
                                     ? root.appController.selectedRoomPresence
                                     : (root.appController.selectedRoomIsOnline ? "online" : ""))
                                  : ""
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
                // Call & Video gated cleanly by Rust `can_start_call_in_room` (hidden on AI chats!).
                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Repeater {
                        model: {
                            const canCall = Boolean(root.appController && root.appController.selectedRoomCanStartCall)
                            const actions = []
                            if (canCall) {
                                actions.push({
                                    id: "call",
                                    icon: ClarityIcons.callPhone,
                                    label: ClarityStrings.profileCall,
                                    enabled: true
                                })
                                actions.push({
                                    id: "video",
                                    icon: ClarityIcons.callVideo,
                                    label: ClarityStrings.callsAcceptVideo,
                                    enabled: true
                                })
                            }
                            actions.push({
                                id: "mute",
                                icon: (root.appController && root.appController.selectedRoomIsMuted)
                                      ? ClarityIcons.actionUnmute : ClarityIcons.actionMute,
                                label: (root.appController && root.appController.selectedRoomIsMuted)
                                       ? "Unmute" : "Mute",
                                enabled: true
                            })
                            actions.push({
                                id: root.isGroup ? "add" : "search",
                                icon: root.isGroup ? ClarityIcons.peopleUserPlus : ClarityIcons.actionSearch,
                                label: root.isGroup ? "Add" : ClarityStrings.inspectorSearch,
                                enabled: true
                            })
                            return actions
                        }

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
                                    if (modelData.id === "call") {
                                        root.appController.startVoiceCall()
                                    } else if (modelData.id === "video") {
                                        root.appController.startVideoCall()
                                    } else if (modelData.id === "mute") {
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
                // SHARED CONTENT SHORTCUT WITH LIVE COUNTS (Contact Info & Group Info)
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

                    Flow {
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        ClarityPill {
                            objectName: "overviewSharedMediaPill"
                            text: root.sharedPillLabel(ClarityStrings.inspectorSharedMedia, root.mediaCount)
                            onClicked: if (root.appController) root.appController.openSharedContentTab("media")
                        }
                        ClarityPill {
                            objectName: "overviewSharedFilesPill"
                            text: root.sharedPillLabel(ClarityStrings.inspectorSharedFiles, root.filesCount)
                            onClicked: if (root.appController) root.appController.openSharedContentTab("files")
                        }
                        ClarityPill {
                            objectName: "overviewSharedLinksPill"
                            text: root.sharedPillLabel(ClarityStrings.inspectorSharedLinks, root.linksCount)
                            onClicked: if (root.appController) root.appController.openSharedContentTab("links")
                        }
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
                            id: memberRowDelegate
                            required property string displayName
                            required property string avatarMonogram
                            required property int avatarColorIndex
                            required property string roleLabel
                            required property bool isOnline
                            required property string presence

                            Layout.fillWidth: true
                            Layout.preferredHeight: 40

                            RowLayout {
                                anchors.fill: parent
                                spacing: ClarityTokens.space_s8

                                ClarityAvatar {
                                    monogram: memberRowDelegate.avatarMonogram
                                    colorIndex: memberRowDelegate.avatarColorIndex
                                    size: ClarityTokens.avatar_compact
                                    presence: memberRowDelegate.presence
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
