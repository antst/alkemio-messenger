import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Alkemio.Clarity

// Full-window Clarity Calls Stage (ADR-0013 / Slice 6 / WP-UI6):
// - Enforces single call surface via Rust `resolve_call_surface(hasActiveCall, stageExpanded)`.
// - 16:9 tiles, 72 px circular avatar on tinted dark surface, bottom-left normalized name chip ("You"),
//   2 px success speaking ring, Grid / Speaker / Share focus layouts, single floating surfaceHud capsule.
Rectangle {
    id: root

    property var appController: null
    property bool isUndocked: false
    signal openScreenSharePickerRequested()

    readonly property bool activeStage: isUndocked
        ? Boolean(appController && appController.hasActiveCall && appController.activeCallUndocked)
        : Boolean(appController && appController.callSurfaceMode === "stage")
    readonly property string layoutMode: (appController && appController.callLayoutMode) ? appController.callLayoutMode : "grid"
    readonly property var participants: (appController && appController.callParticipants) ? appController.callParticipants : []
    readonly property int gridColumns: (appController && appController.callGridColumns > 0) ? appController.callGridColumns : 2
    readonly property bool isSharing: Boolean(appController && appController.callScreenSharing)
    readonly property string sharingTitle: (appController && appController.callSharingSourceTitle) ? appController.callSharingSourceTitle : ""
    readonly property string sharingParticipantId: (appController && appController.callSharingParticipantId) ? appController.callSharingParticipantId : ""
    readonly property bool hasActiveShare: Boolean(
        appController && (appController.hasActiveScreenShare || appController.callScreenSharing || sharingParticipantId.length > 0))
    readonly property string sharingPresenterName: {
        if (appController && appController.callSharingPresenterName && appController.callSharingPresenterName.length > 0) {
            return appController.callSharingPresenterName
        }
        return isSharing ? ClarityStrings.callsYou : ""
    }
    readonly property bool callChatOpen: Boolean(appController && appController.callChatVisible)
    readonly property int callChatUnread: (appController && appController.callChatUnreadCount > 0) ? appController.callChatUnreadCount : 0
    readonly property var videoHub: (appController && appController.callVideoHub) ? appController.callVideoHub : null
    readonly property var mediaDevices: (appController && appController.mediaDevices) ? appController.mediaDevices : null
    // CallStage always sits on dark `surfaceStage` (#0E0F11), so pin live status & speaking-ring
    // green to dark-stage contrast even when the outer app theme is Light.
    readonly property color stageSuccess: "#3DD68C"
    property int videoStreamEpoch: 0
    // Test hook for deterministic software-renderer unit tests on GPU hosts (always false in production).
    property bool forceSoftwareFrameFallback: false
    readonly property bool isSoftwareRenderer: forceSoftwareFrameFallback || GraphicsInfo.api === GraphicsInfo.Software

    function openDeviceFlyout() {
        const inCount = (root.mediaDevices && root.mediaDevices.audioInputs) ? root.mediaDevices.audioInputs.length : 0
        const outCount = (root.mediaDevices && root.mediaDevices.audioOutputs) ? root.mediaDevices.audioOutputs.length : 0
        const camCount = (root.mediaDevices && root.mediaDevices.videoInputs) ? root.mediaDevices.videoInputs.length : 0
        const rowH = 34
        const rowsH = (Math.max(1, inCount) + Math.max(1, outCount) + Math.max(1, camCount)) * rowH
        const chromeH = 3 * 22 + 2 * 14 + ClarityTokens.space_s24 + ClarityTokens.space_s16
        deviceFlyout.height = Math.min(440, rowsH + chromeH)
        deviceFlyout.openAnchoredTo(deviceBtn, "top")
    }

    function openDeviceFlyoutForQa() {
        openDeviceFlyout()
    }

    Connections {
        target: root.videoHub
        enabled: root.videoHub !== null
        ignoreUnknownSignals: true
        function onActiveStreamsChanged() {
            root.videoStreamEpoch += 1
        }
    }

    visible: activeStage
    color: ClarityTokens.surfaceStage
    z: 180

    // Reusable 16:9 Clarity Call Participant Tile
    component CallTile: Rectangle {
        id: tile
        property var participant: ({})
        property bool compact: false
        property bool streamActive: false

        readonly property string participantId: (participant && participant.id) ? String(participant.id) : ""
        readonly property bool speaking: Boolean(participant && participant.isSpeaking)
        readonly property bool muted: Boolean(participant && participant.isMuted)
        readonly property bool hasCamera: Boolean(participant && participant.hasCamera)
        readonly property bool hasLiveVideo: {
            void root.videoStreamEpoch
            return Boolean(streamActive && root.videoHub && participantId.length > 0 &&
                           root.videoHub.hasActiveFrame(participantId, false))
        }
        property string attachedParticipantId: ""

        function syncVideoSink() {
            const wantId = streamActive ? participantId : ""
            if (attachedParticipantId === wantId) {
                return
            }
            if (root.videoHub && attachedParticipantId.length > 0) {
                root.videoHub.detachSink(attachedParticipantId, false, tileVideoOut.videoSink)
            }
            attachedParticipantId = wantId
            if (root.videoHub && attachedParticipantId.length > 0) {
                root.videoHub.attachSink(attachedParticipantId, false, tileVideoOut.videoSink)
            }
        }

        Component.onCompleted: syncVideoSink()
        onParticipantIdChanged: syncVideoSink()
        onStreamActiveChanged: syncVideoSink()
        Component.onDestruction: {
            if (root.videoHub && attachedParticipantId.length > 0) {
                root.videoHub.detachSink(attachedParticipantId, false, tileVideoOut.videoSink)
            }
        }

        radius: 12
        color: "#1A1D22"
        clip: true

        // Subtle camera-on gradient backdrop when local/remote camera is active before first frame arrives
        Rectangle {
            visible: tile.hasCamera && !tile.hasLiveVideo
            anchors.fill: parent
            radius: tile.radius
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#15323B" }
                GradientStop { position: 1.0; color: "#161B22" }
            }
        }

        // Real Qt Multimedia live video tile surface fed by CallVideoHub (RGBA/BGRA/I420 at 30fps)
        VideoOutput {
            id: tileVideoOut
            objectName: "callTileVideoOutput"
            readonly property bool isLocalTile: Boolean(tile.participant && tile.participant.isLocal)
            anchors.fill: parent
            visible: tile.hasLiveVideo
            fillMode: VideoOutput.PreserveAspectCrop
            transform: Scale {
                origin.x: tileVideoOut.width / 2
                xScale: tileVideoOut.isLocalTile ? -1 : 1
            }
        }

        // Center 72 px (or 44 px in filmstrip) circular avatar (shown whenever no live video frame is active)
        ClarityAvatar {
            visible: !tile.hasLiveVideo
            anchors.centerIn: parent
            size: tile.compact ? 44 : ClarityTokens.avatar_info
            mxcUri: (tile.participant && tile.participant.avatarMxc) ? tile.participant.avatarMxc : ""
            monogram: (tile.participant && tile.participant.avatarMonogram) ? tile.participant.avatarMonogram : "?"
            colorIndex: (tile.participant && tile.participant.avatarColorIndex !== undefined) ? tile.participant.avatarColorIndex : 0
            ringColor: tile.hasCamera ? "#15262E" : "#1A1D22"
        }

        // Bottom-left normalized name chip (local participant ALWAYS "You")
        Rectangle {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: tile.compact ? ClarityTokens.space_s8 : ClarityTokens.space_s12
            height: tile.compact ? 24 : 28
            width: chipRow.implicitWidth + ClarityTokens.space_s16
            radius: ClarityTokens.radius_capsule
            color: ClarityTokens.surfaceHud

            Row {
                id: chipRow
                anchors.centerIn: parent
                spacing: ClarityTokens.space_s4

                ClarityIcon {
                    visible: tile.muted
                    anchors.verticalCenter: parent.verticalCenter
                    iconUrl: ClarityIcons.composerMicOff
                    size: 12
                    color: ClarityTokens.danger
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: (tile.participant && tile.participant.displayName) ? tile.participant.displayName : ""
                    color: "#F2F4F6"
                    font.pixelSize: tile.compact ? ClarityTokens.fontSize_caption : ClarityTokens.fontSize_secondary
                    font.weight: Font.Medium
                }
            }
        }

        // 2 px success speaking ring with smooth fade (respects Reduce Motion)
        Rectangle {
            anchors.fill: parent
            radius: tile.radius
            color: "transparent"
            border.width: 2
            border.color: root.stageSuccess
            opacity: tile.speaking ? 1.0 : 0.0

            Behavior on opacity {
                enabled: Clarity.fastMs > 0
                NumberAnimation { duration: Clarity.fastMs }
            }
        }

        // Subtle resting hairline border when not speaking
        Rectangle {
            anchors.fill: parent
            radius: tile.radius
            color: "transparent"
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.08)
            visible: !tile.speaking
        }
    }

    // Top Stage Header: Room name + elapsed timer chip (left), Sharing pill (center), Actions (right)
    Item {
        id: topBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: ClarityTokens.space_s16
        height: 40
        z: 20

        // Top-left live call chip (elides room title cleanly when Col 2 is narrow alongside Col 3 chat)
        Rectangle {
            id: topLeftChip
            objectName: "callStageTopChip"
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            height: 36
            readonly property real maxAvailableW: Math.max(120, topBar.width - topRightControls.width - ClarityTokens.space_s12)
            width: Math.min(maxAvailableW, topChipRow.implicitWidth + ClarityTokens.space_s24)
            radius: ClarityTokens.radius_capsule
            color: ClarityTokens.surfaceHud
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.10)

            RowLayout {
                id: topChipRow
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    Layout.preferredWidth: 8
                    Layout.preferredHeight: 8
                    radius: 4
                    color: root.stageSuccess
                }

                Text {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: (root.appController && root.appController.callRoomTitle) ? root.appController.callRoomTitle : ""
                    color: "#F2F4F6"
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    elide: Text.ElideRight
                }

                Text {
                    objectName: "callStageElapsedText"
                    Layout.alignment: Qt.AlignVCenter
                    text: (root.appController && root.appController.callElapsedText) ? root.appController.callElapsedText : "00:00"
                    color: "#A3ACB5"
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    font.family: "monospace"
                }
            }
        }

        // Top-center local screen sharing status pill
        Rectangle {
            objectName: "callStageSharingPill"
            visible: root.isSharing
            anchors.centerIn: parent
            height: 34
            width: sharePillRow.implicitWidth + ClarityTokens.space_s24
            radius: ClarityTokens.radius_capsule
            color: Qt.rgba(0.18, 0.77, 0.85, 0.22)
            border.width: 1
            border.color: ClarityTokens.accent

            Row {
                id: sharePillRow
                anchors.centerIn: parent
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    iconUrl: ClarityIcons.callScreenShare
                    size: 14
                    color: "#2EC4DA"
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: ClarityStrings.format(ClarityStrings.callsYouAreSharing, { title: root.sharingTitle })
                    color: "#F2F4F6"
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    font.weight: Font.Medium
                }

                ClarityButton {
                    anchors.verticalCenter: parent.verticalCenter
                    variant: "ghost"
                    implicitHeight: 24
                    text: ClarityStrings.callsStopSharing
                    onClicked: if (root.appController) root.appController.stopScreenShare()
                }
            }
        }

        // Top-right actions: Chat toggle + Undock/Dock + Back to chat (docked only)
        Row {
            id: topRightControls
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: ClarityTokens.space_s8

            // In-Call Chat toggle pill (with unread badge when closed)
            Rectangle {
                height: 36
                width: chatBtnRow.implicitWidth + ClarityTokens.space_s24
                radius: ClarityTokens.radius_capsule
                color: root.callChatOpen
                       ? Qt.rgba(0.18, 0.77, 0.85, 0.24)
                       : (chatBtnArea.containsMouse ? Qt.rgba(1, 1, 1, 0.14) : ClarityTokens.surfaceHud)
                border.width: 1
                border.color: root.callChatOpen ? ClarityTokens.accent : Qt.rgba(1, 1, 1, 0.12)

                Row {
                    id: chatBtnRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: ClarityIcons.callChat
                        size: 15
                        color: root.callChatOpen ? "#2EC4DA" : "#F2F4F6"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: ClarityStrings.callsChat
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.Medium
                    }

                    Rectangle {
                        objectName: "callChatUnreadBadge"
                        visible: !root.callChatOpen && root.callChatUnread > 0
                        anchors.verticalCenter: parent.verticalCenter
                        height: 18
                        width: Math.max(18, unreadTxt.implicitWidth + 10)
                        radius: 9
                        color: ClarityTokens.accent

                        Text {
                            id: unreadTxt
                            anchors.centerIn: parent
                            text: root.callChatUnread > 99 ? "99+" : String(root.callChatUnread)
                            color: ClarityTokens.textOnAccent
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                        }
                    }
                }

                MouseArea {
                    id: chatBtnArea
                    objectName: "callTopChatBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: root.callChatOpen ? ClarityStrings.callsHideChat : ClarityStrings.callsShowChat
                    onClicked: if (root.appController) root.appController.toggleCallChat()
                }
            }

            // Undock (when docked) / Dock (when undocked) pill
            Rectangle {
                height: 36
                width: dockBtnRow.implicitWidth + ClarityTokens.space_s24
                radius: ClarityTokens.radius_capsule
                color: dockBtnArea.containsMouse ? Qt.rgba(1, 1, 1, 0.14) : ClarityTokens.surfaceHud
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.12)

                Row {
                    id: dockBtnRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: root.isUndocked ? ClarityIcons.callDock : ClarityIcons.callUndock
                        size: 15
                        color: "#F2F4F6"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.isUndocked ? ClarityStrings.callsDock : ClarityStrings.callsUndock
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.Medium
                    }
                }

                MouseArea {
                    id: dockBtnArea
                    objectName: root.isUndocked ? "callTopDockBtn" : "callTopUndockBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: root.isUndocked ? ClarityStrings.callsDock : ClarityStrings.callsUndock
                    onClicked: {
                        if (!root.appController) return
                        if (root.isUndocked) root.appController.dockCallWindow()
                        else root.appController.undockCallWindow()
                    }
                }
            }

            // "Back to chat" minimize button (docked only)
            Rectangle {
                visible: !root.isUndocked
                height: 36
                width: backBtnRow.implicitWidth + ClarityTokens.space_s24
                radius: ClarityTokens.radius_capsule
                color: backArea.containsMouse ? Qt.rgba(1, 1, 1, 0.14) : ClarityTokens.surfaceHud
                border.width: 1
                border.color: Qt.rgba(1, 1, 1, 0.12)

                Row {
                    id: backBtnRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: ClarityIcons.actionChevronLeft
                        size: 15
                        color: "#F2F4F6"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: ClarityStrings.callsBackToChat
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.Medium
                    }
                }

                MouseArea {
                    id: backArea
                    objectName: "callBackToChatButton"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: ClarityStrings.callsBackToChat
                    onClicked: if (root.appController) root.appController.minimizeCallStage()
                }
            }
        }
    }

    // Center Stage Area (Grid | Speaker | Share focus)
    Item {
        id: stageArea
        anchors.top: topBar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hudCapsule.top
        anchors.margins: ClarityTokens.space_s20

        // 1. GRID LAYOUT (16:9 tiles arranged by Rust compute_call_grid_columns + dedicated Screen Share tile)
        Grid {
            id: callGrid
            objectName: "callStageGrid"
            visible: root.layoutMode === "grid"
            anchors.centerIn: parent
            readonly property int totalTiles: root.participants.length + (root.hasActiveShare ? 1 : 0)
            columns: {
                const baseCols = Math.max(1, root.gridColumns)
                if (totalTiles <= 1) return 1
                if (totalTiles <= 4) return Math.max(2, baseCols)
                return Math.max(3, baseCols)
            }
            columnSpacing: ClarityTokens.space_s12
            rowSpacing: ClarityTokens.space_s12

            readonly property int rowCount: Math.max(1, Math.ceil(totalTiles / columns))
            readonly property real maxTileW: (stageArea.width - (columns - 1) * columnSpacing) / columns
            readonly property real maxTileH: (stageArea.height - (rowCount - 1) * rowSpacing) / rowCount
            readonly property real tileW: Math.floor(Math.max(180, Math.min(maxTileW, maxTileH * 16.0 / 9.0)))
            readonly property real tileH: Math.floor(tileW * 9.0 / 16.0)

            // Dedicated visible 16:9 Screen Share Tile so manual Grid NEVER hides a live screen share!
            Rectangle {
                id: gridShareTile
                objectName: "callGridScreenShareTile"
                visible: root.hasActiveShare
                width: visible ? callGrid.tileW : 0
                height: visible ? callGrid.tileH : 0
                radius: 12
                color: "#14171C"
                border.width: 1.5
                border.color: Qt.rgba(0.18, 0.77, 0.85, 0.65)
                clip: true

                readonly property bool streamActive: root.activeStage && root.layoutMode === "grid" && root.hasActiveShare
                readonly property bool hasLiveShareVideo: {
                    void root.videoStreamEpoch
                    return Boolean(streamActive && root.videoHub && root.sharingParticipantId.length > 0 &&
                                   root.videoHub.hasActiveFrame(root.sharingParticipantId, true))
                }
                property string attachedShareId: ""

                function syncGridShareSink() {
                    const wantId = streamActive ? root.sharingParticipantId : ""
                    if (attachedShareId === wantId) {
                        return
                    }
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.detachSink(attachedShareId, true, gridShareVideoOut.videoSink)
                    }
                    attachedShareId = wantId
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.attachSink(attachedShareId, true, gridShareVideoOut.videoSink)
                    }
                }

                Component.onCompleted: syncGridShareSink()
                onStreamActiveChanged: syncGridShareSink()
                Connections {
                    target: root
                    function onSharingParticipantIdChanged() { gridShareTile.syncGridShareSink() }
                }
                Component.onDestruction: {
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.detachSink(attachedShareId, true, gridShareVideoOut.videoSink)
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#152831" }
                        GradientStop { position: 1.0; color: "#11161C" }
                    }
                }

                VideoOutput {
                    id: gridShareVideoOut
                    objectName: "callGridShareVideoOutput"
                    anchors.fill: parent
                    visible: gridShareTile.hasLiveShareVideo && !root.isSoftwareRenderer
                    fillMode: VideoOutput.PreserveAspectFit
                }

                // Software-scenegraph fallback (e.g. offscreen QA or non-RHI Linux VMs/RDP)
                Image {
                    id: gridShareSoftwareImage
                    objectName: "callGridShareSoftwareImage"
                    readonly property bool useSoftwareFrameImage: gridShareTile.hasLiveShareVideo && root.isSoftwareRenderer
                    property int softwareFrameTick: 0
                    anchors.fill: parent
                    visible: useSoftwareFrameImage
                    fillMode: Image.PreserveAspectFit
                    cache: false
                    smooth: true
                    source: visible && root.sharingParticipantId.length > 0
                            ? ("image://alkemio-call-frame/screen/" + encodeURIComponent(root.sharingParticipantId) +
                               "?e=" + root.videoStreamEpoch + "&t=" + softwareFrameTick)
                            : ""

                    Timer {
                        id: gridShareSoftwareTimer
                        objectName: "callGridShareSoftwareTimer"
                        interval: 66
                        repeat: true
                        running: gridShareSoftwareImage.useSoftwareFrameImage && gridShareSoftwareImage.visible
                        onTriggered: gridShareSoftwareImage.softwareFrameTick += 1
                    }
                }

                // Calm centered icon when awaiting first frame (bottom-left chip owns the presenter label)
                Rectangle {
                    visible: !gridShareTile.hasLiveShareVideo
                    anchors.centerIn: parent
                    width: 56
                    height: 56
                    radius: 28
                    color: Qt.rgba(0.18, 0.77, 0.85, 0.18)
                    border.width: 1
                    border.color: Qt.rgba(0.18, 0.77, 0.85, 0.45)

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: ClarityIcons.callScreenShare
                        size: 24
                        color: "#2EC4DA"
                    }
                }

                // Bottom-left screen share tile chip
                Rectangle {
                    anchors.left: parent.left
                    anchors.bottom: parent.bottom
                    anchors.margins: ClarityTokens.space_s12
                    height: 28
                    width: gridShareChipRow.implicitWidth + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceHud

                    Row {
                        id: gridShareChipRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.callScreenShare
                            size: 12
                            color: "#2EC4DA"
                        }

                        Text {
                            objectName: "callGridShareTileLabel"
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.format(ClarityStrings.callsScreenShareTile, {
                                name: root.sharingPresenterName.length > 0 ? root.sharingPresenterName : ClarityStrings.callsYou
                            })
                            color: "#F2F4F6"
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            font.weight: Font.Medium
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: ClarityStrings.callsLayoutShareFocus
                    onClicked: if (root.appController) root.appController.setCallLayoutMode("share_focus")
                }
            }

            Repeater {
                model: root.participants

                CallTile {
                    required property var modelData
                    participant: modelData
                    streamActive: root.activeStage && root.layoutMode === "grid"
                    width: callGrid.tileW
                    height: callGrid.tileH
                }
            }
        }

        // 2. SPEAKER LAYOUT (Featured speaking participant + compact bottom strip)
        ColumnLayout {
            objectName: "callStageSpeaker"
            visible: root.layoutMode === "speaker"
            anchors.fill: parent
            spacing: ClarityTokens.space_s12

            CallTile {
                Layout.fillWidth: true
                Layout.fillHeight: true
                streamActive: root.activeStage && root.layoutMode === "speaker"
                participant: {
                    for (let i = 0; i < root.participants.length; ++i) {
                        if (root.participants[i].isSpeaking) return root.participants[i]
                    }
                    return root.participants.length > 0 ? root.participants[0] : ({})
                }
            }

            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredHeight: 108
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: root.participants

                    CallTile {
                        required property var modelData
                        participant: modelData
                        compact: true
                        streamActive: false
                        width: 192
                        height: 108
                    }
                }
            }
        }

        // 3. SHARE FOCUS LAYOUT (Large shared screen stage + horizontal participant filmstrip)
        ColumnLayout {
            objectName: "callStageShareFocus"
            visible: root.layoutMode === "share_focus"
            anchors.fill: parent
            spacing: ClarityTokens.space_s12

            Rectangle {
                id: shareStageFrame
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 12
                color: "#14171C"
                border.width: 1.5
                border.color: Qt.rgba(0.18, 0.77, 0.85, 0.55)
                clip: true

                // Subtle full-frame dark radial-like ambient gradient for the live sharing stage
                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#15242B" }
                        GradientStop { position: 0.55; color: "#13171D" }
                        GradientStop { position: 1.0; color: "#0F1217" }
                    }
                }

                // Clean macOS-parity live Share Focus surface:
                // - Renders real 30fps shared screen VideoOutput when frames arrive via CallVideoHub.
                // - Falls back cleanly to a calm, non-repetitive status card (source title & Stop Sharing
                //   live exclusively in the top-center sharing pill so nothing is duplicated).
                readonly property bool streamActive: root.activeStage && root.layoutMode === "share_focus" && root.hasActiveShare
                readonly property bool hasLiveShareVideo: {
                    void root.videoStreamEpoch
                    return Boolean(streamActive && root.videoHub && root.sharingParticipantId.length > 0 &&
                                   root.videoHub.hasActiveFrame(root.sharingParticipantId, true))
                }
                property string attachedShareId: ""

                function syncShareSink() {
                    const wantId = streamActive ? root.sharingParticipantId : ""
                    if (attachedShareId === wantId) {
                        return
                    }
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.detachSink(attachedShareId, true, shareVideoOut.videoSink)
                    }
                    attachedShareId = wantId
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.attachSink(attachedShareId, true, shareVideoOut.videoSink)
                    }
                }

                Component.onCompleted: syncShareSink()
                onStreamActiveChanged: syncShareSink()
                Connections {
                    target: root
                    function onSharingParticipantIdChanged() {
                        shareStageFrame.syncShareSink()
                    }
                }
                Component.onDestruction: {
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.detachSink(attachedShareId, true, shareVideoOut.videoSink)
                    }
                }

                VideoOutput {
                    id: shareVideoOut
                    objectName: "callShareVideoOutput"
                    anchors.fill: parent
                    visible: shareStageFrame.hasLiveShareVideo && !root.isSoftwareRenderer
                    fillMode: VideoOutput.PreserveAspectFit
                }

                // Software-scenegraph fallback (e.g. offscreen QA or non-RHI Linux VMs/RDP)
                Image {
                    id: shareFocusSoftwareImage
                    objectName: "callShareFocusSoftwareImage"
                    readonly property bool useSoftwareFrameImage: shareStageFrame.hasLiveShareVideo && root.isSoftwareRenderer
                    property int softwareFrameTick: 0
                    anchors.fill: parent
                    visible: useSoftwareFrameImage
                    fillMode: Image.PreserveAspectFit
                    cache: false
                    smooth: true
                    source: visible && root.sharingParticipantId.length > 0
                            ? ("image://alkemio-call-frame/screen/" + encodeURIComponent(root.sharingParticipantId) +
                               "?e=" + root.videoStreamEpoch + "&t=" + softwareFrameTick)
                            : ""

                    Timer {
                        id: shareFocusSoftwareTimer
                        objectName: "callShareFocusSoftwareTimer"
                        interval: 66
                        repeat: true
                        running: shareFocusSoftwareImage.useSoftwareFrameImage && shareFocusSoftwareImage.visible
                        onTriggered: shareFocusSoftwareImage.softwareFrameTick += 1
                    }
                }

                ColumnLayout {
                    visible: !shareStageFrame.hasLiveShareVideo
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s12

                    Rectangle {
                        Layout.alignment: Qt.AlignHCenter
                        width: 64
                        height: 64
                        radius: 32
                        color: Qt.rgba(0.18, 0.77, 0.85, 0.16)
                        border.width: 1
                        border.color: Qt.rgba(0.18, 0.77, 0.85, 0.45)

                        ClarityIcon {
                            anchors.centerIn: parent
                            iconUrl: ClarityIcons.callScreenShare
                            size: 28
                            color: "#2EC4DA"
                        }
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: root.isSharing
                              ? qsTr("Screen share active")
                              : ClarityStrings.format(ClarityStrings.callsScreenShareTile, {
                                    name: root.sharingPresenterName.length > 0 ? root.sharingPresenterName : "Participant"
                                })
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_title + 2
                        font.weight: ClarityTokens.fontWeight_title
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: root.isSharing
                              ? qsTr("Everyone in this call can see your shared screen")
                              : qsTr("Connecting shared screen…")
                        color: "#A3ACB5"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }

                // Bottom-left presenter badge shown ONLY when live remote video is visible
                // (avoids duplicating the presenter name while the centered connecting card is shown)
                Rectangle {
                    visible: shareStageFrame.hasLiveShareVideo && !root.isSharing && root.hasActiveShare
                    anchors.left: parent.left
                    anchors.bottom: parent.bottom
                    anchors.margins: ClarityTokens.space_s12
                    height: 28
                    width: shareBadgeRow.implicitWidth + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_capsule
                    color: ClarityTokens.surfaceHud

                    Row {
                        id: shareBadgeRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.callScreenShare
                            size: 13
                            color: "#2EC4DA"
                        }

                        Text {
                            objectName: "callShareFocusPresenterLabel"
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.format(ClarityStrings.callsScreenShareTile, {
                                name: root.sharingPresenterName.length > 0 ? root.sharingPresenterName : "Participant"
                            })
                            color: "#F2F4F6"
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            font.weight: Font.Medium
                        }
                    }
                }
            }

            // Bottom participant filmstrip
            Row {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredHeight: 108
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: root.participants

                    CallTile {
                        required property var modelData
                        participant: modelData
                        compact: true
                        streamActive: root.activeStage && root.layoutMode === "share_focus"
                        width: 192
                        height: 108
                    }
                }
            }
        }
    }

    // Single Floating Bottom-Center `surfaceHud` Control Capsule
    Rectangle {
        id: hudCapsule
        objectName: "callStageHud"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: ClarityTokens.space_s24
        height: 60
        width: hudRow.implicitWidth + ClarityTokens.space_s24
        radius: ClarityTokens.radius_capsule
        color: ClarityTokens.surfaceHud
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.12)
        z: 30

        Row {
            id: hudRow
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s12

            // Mic 44 px circle
            Rectangle {
                readonly property bool micOn: Boolean(root.appController && root.appController.callMicEnabled)
                width: 44
                height: 44
                radius: 22
                color: !micOn ? Qt.rgba(0.85, 0.18, 0.13, 0.28)
                              : (micArea.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.10))

                ClarityIcon {
                    anchors.centerIn: parent
                    iconUrl: parent.micOn ? ClarityIcons.composerMic : ClarityIcons.composerMicOff
                    size: 18
                    color: parent.micOn ? "#F2F4F6" : "#FF6B60"
                }

                MouseArea {
                    id: micArea
                    objectName: "callHudMicBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: parent.micOn ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic
                    onClicked: if (root.appController) root.appController.toggleCallMic()
                }
            }

            // Camera 44 px circle
            Rectangle {
                readonly property bool camOn: Boolean(root.appController && root.appController.callCameraEnabled)
                width: 44
                height: 44
                radius: 22
                color: camOn ? Qt.rgba(0.18, 0.77, 0.85, 0.28)
                             : (camArea.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.10))

                ClarityIcon {
                    anchors.centerIn: parent
                    iconUrl: parent.camOn ? ClarityIcons.callVideo : ClarityIcons.callVideoOff
                    size: 18
                    color: parent.camOn ? "#2EC4DA" : "#F2F4F6"
                }

                MouseArea {
                    id: camArea
                    objectName: "callHudCameraBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: parent.camOn ? ClarityStrings.callsCameraOff : ClarityStrings.callsCameraOn
                    onClicked: if (root.appController) root.appController.toggleCallCamera()
                }
            }

            // Audio & Camera device switcher 44 px circle (live QMediaDevices picker)
            Rectangle {
                id: deviceBtn
                width: 44
                height: 44
                radius: 22
                color: deviceFlyout.visible ? Qt.rgba(0.18, 0.77, 0.85, 0.28)
                                            : (deviceArea.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.10))

                ClarityIcon {
                    anchors.centerIn: parent
                    iconUrl: ClarityIcons.navSettings
                    size: 17
                    color: deviceFlyout.visible ? "#2EC4DA" : "#F2F4F6"
                }

                MouseArea {
                    id: deviceArea
                    objectName: "callHudDevicesBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Audio and video devices")
                    onClicked: {
                        if (deviceFlyout.visible) {
                            deviceFlyout.close()
                        } else {
                            if (root.mediaDevices) root.mediaDevices.refreshDevices()
                            root.openDeviceFlyout()
                        }
                    }
                }
            }

            // Share Screen 44 px circle
            Rectangle {
                width: 44
                height: 44
                radius: 22
                color: root.isSharing ? Qt.rgba(0.18, 0.77, 0.85, 0.30)
                                      : (shareArea.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.10))

                ClarityIcon {
                    anchors.centerIn: parent
                    iconUrl: root.isSharing ? ClarityIcons.callScreenShareOff : ClarityIcons.callScreenShare
                    size: 18
                    color: root.isSharing ? "#2EC4DA" : "#F2F4F6"
                }

                MouseArea {
                    id: shareArea
                    objectName: "callHudShareBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: root.isSharing ? ClarityStrings.callsStopSharing : ClarityStrings.callsShareScreen
                    onClicked: {
                        if (!root.appController) return
                        if (root.isSharing) root.appController.stopScreenShare()
                        else root.openScreenSharePickerRequested()
                    }
                }
            }

            // Layout switcher pill (Grid | Speaker | Share focus)
            Rectangle {
                height: 44
                width: layoutLblRow.implicitWidth + ClarityTokens.space_s24
                radius: 22
                color: layoutArea.containsMouse ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.10)

                Row {
                    id: layoutLblRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s4

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: ClarityIcons.actionFilter
                        size: 15
                        color: "#F2F4F6"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.layoutMode === "speaker"
                              ? ClarityStrings.callsLayoutSpeaker
                              : (root.layoutMode === "share_focus"
                                 ? ClarityStrings.callsLayoutShareFocus
                                 : ClarityStrings.callsLayoutGrid)
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.Medium
                    }
                }

                MouseArea {
                    id: layoutArea
                    objectName: "callHudLayoutBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: ClarityStrings.callsLayoutGrid
                    onClicked: {
                        if (!root.appController) return
                        if (root.layoutMode === "grid") root.appController.setCallLayoutMode("speaker")
                        else if (root.layoutMode === "speaker" && root.hasActiveShare) root.appController.setCallLayoutMode("share_focus")
                        else root.appController.setCallLayoutMode("grid")
                    }
                }
            }

            // People count chip
            Rectangle {
                height: 44
                width: pplRow.implicitWidth + ClarityTokens.space_s20
                radius: 22
                color: Qt.rgba(1, 1, 1, 0.10)

                Row {
                    id: pplRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s4

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: ClarityIcons.peopleUsers
                        size: 16
                        color: "#F2F4F6"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: String(root.participants.length)
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.DemiBold
                    }
                }
            }

            // ONE single red "Leave" pill
            Rectangle {
                height: 44
                width: leaveRow.implicitWidth + ClarityTokens.space_s24
                radius: 22
                color: leaveArea.containsMouse ? "#E03A2E" : "#D92D20"

                Row {
                    id: leaveRow
                    anchors.centerIn: parent
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        anchors.verticalCenter: parent.verticalCenter
                        iconUrl: ClarityIcons.callPhoneOff
                        size: 16
                        color: "#FFFFFF"
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: ClarityStrings.callsLeave
                        color: "#FFFFFF"
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: leaveArea
                    objectName: "callHudLeaveBtn"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: ClarityStrings.callsLeave
                    onClicked: if (root.appController) root.appController.leaveCall()
                }
            }
        }
    }

    // Live QMediaDevices Audio & Camera Device Switcher Flyout
    ClarityFlyout {
        id: deviceFlyout
        objectName: "callDeviceFlyout"
        width: 300
        z: 220

        Flickable {
            anchors.fill: parent
            clip: true
            contentWidth: width
            contentHeight: deviceFlyoutCol.implicitHeight
            interactive: contentHeight > height

            ColumnLayout {
                id: deviceFlyoutCol
                width: parent.width
                spacing: ClarityTokens.space_s4

                Text {
                    text: qsTr("Microphone")
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    font.weight: Font.DemiBold
                }

                ClarityButton {
                    objectName: "callDeviceDefaultMicBtn"
                    readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedAudioInputId === "")
                    Layout.fillWidth: true
                    variant: "ghost"
                    alignLeft: true
                    implicitHeight: 30
                    active: isSel
                    iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.composerMic
                    text: (root.mediaDevices && root.mediaDevices.systemDefaultAudioInputLabel)
                          ? root.mediaDevices.systemDefaultAudioInputLabel
                          : qsTr("System Default")
                    onClicked: {
                        if (root.mediaDevices) root.mediaDevices.selectAudioInput("")
                        deviceFlyout.close()
                    }
                }

                Repeater {
                    model: (root.mediaDevices && root.mediaDevices.audioInputs) ? root.mediaDevices.audioInputs : []
                    ClarityButton {
                        required property var modelData
                        readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedAudioInputId === modelData.id)
                        Layout.fillWidth: true
                        variant: "ghost"
                        alignLeft: true
                        implicitHeight: 30
                        active: isSel
                        iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.composerMic
                        text: modelData.description || qsTr("Default microphone")
                        onClicked: {
                            if (root.mediaDevices) root.mediaDevices.selectAudioInput(modelData.id)
                            deviceFlyout.close()
                        }
                    }
                }

                Text {
                    visible: Boolean(!root.mediaDevices || !root.mediaDevices.audioInputs || root.mediaDevices.audioInputs.length === 0)
                    text: qsTr("No microphones detected")
                    color: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.topMargin: ClarityTokens.space_s4
                    Layout.bottomMargin: ClarityTokens.space_s4
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                Text {
                    text: qsTr("Speaker")
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    font.weight: Font.DemiBold
                }

                ClarityButton {
                    objectName: "callDeviceDefaultSpeakerBtn"
                    readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedAudioOutputId === "")
                    Layout.fillWidth: true
                    variant: "ghost"
                    alignLeft: true
                    implicitHeight: 30
                    active: isSel
                    iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.callSpeaker
                    text: (root.mediaDevices && root.mediaDevices.systemDefaultAudioOutputLabel)
                          ? root.mediaDevices.systemDefaultAudioOutputLabel
                          : qsTr("System Default")
                    onClicked: {
                        if (root.mediaDevices) root.mediaDevices.selectAudioOutput("")
                        deviceFlyout.close()
                    }
                }

                Repeater {
                    model: (root.mediaDevices && root.mediaDevices.audioOutputs) ? root.mediaDevices.audioOutputs : []
                    ClarityButton {
                        required property var modelData
                        readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedAudioOutputId === modelData.id)
                        Layout.fillWidth: true
                        variant: "ghost"
                        alignLeft: true
                        implicitHeight: 30
                        active: isSel
                        iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.callSpeaker
                        text: modelData.description || qsTr("Default speaker")
                        onClicked: {
                            if (root.mediaDevices) root.mediaDevices.selectAudioOutput(modelData.id)
                            deviceFlyout.close()
                        }
                    }
                }

                Text {
                    visible: Boolean(!root.mediaDevices || !root.mediaDevices.audioOutputs || root.mediaDevices.audioOutputs.length === 0)
                    text: qsTr("No speakers detected")
                    color: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.topMargin: ClarityTokens.space_s4
                    Layout.bottomMargin: ClarityTokens.space_s4
                    height: Clarity.hairline(Screen.devicePixelRatio)
                    color: ClarityTokens.separator
                }

                Text {
                    text: qsTr("Camera")
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    font.weight: Font.DemiBold
                }

                ClarityButton {
                    objectName: "callDeviceDefaultCameraBtn"
                    readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedVideoInputId === "")
                    Layout.fillWidth: true
                    variant: "ghost"
                    alignLeft: true
                    implicitHeight: 30
                    active: isSel
                    iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.callVideo
                    text: (root.mediaDevices && root.mediaDevices.systemDefaultVideoInputLabel)
                          ? root.mediaDevices.systemDefaultVideoInputLabel
                          : qsTr("System Default")
                    onClicked: {
                        if (root.mediaDevices) root.mediaDevices.selectVideoInput("")
                        deviceFlyout.close()
                    }
                }

                Repeater {
                    model: (root.mediaDevices && root.mediaDevices.videoInputs) ? root.mediaDevices.videoInputs : []
                    ClarityButton {
                        required property var modelData
                        readonly property bool isSel: Boolean(root.mediaDevices && root.mediaDevices.selectedVideoInputId === modelData.id)
                        Layout.fillWidth: true
                        variant: "ghost"
                        alignLeft: true
                        implicitHeight: 30
                        active: isSel
                        iconSource: isSel ? ClarityIcons.actionCheck : ClarityIcons.callVideo
                        text: modelData.description || qsTr("Default camera")
                        onClicked: {
                            if (root.mediaDevices) root.mediaDevices.selectVideoInput(modelData.id)
                            deviceFlyout.close()
                        }
                    }
                }

                Text {
                    visible: Boolean(!root.mediaDevices || !root.mediaDevices.videoInputs || root.mediaDevices.videoInputs.length === 0)
                    text: qsTr("No cameras detected")
                    color: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                }
            }
        }
    }
}
