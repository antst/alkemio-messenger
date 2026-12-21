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
    signal openScreenSharePickerRequested()

    readonly property bool activeStage: Boolean(appController && appController.callSurfaceMode === "stage")
    readonly property string layoutMode: (appController && appController.callLayoutMode) ? appController.callLayoutMode : "grid"
    readonly property var participants: (appController && appController.callParticipants) ? appController.callParticipants : []
    readonly property int gridColumns: (appController && appController.callGridColumns > 0) ? appController.callGridColumns : 2
    readonly property bool isSharing: Boolean(appController && appController.callScreenSharing)
    readonly property string sharingTitle: (appController && appController.callSharingSourceTitle) ? appController.callSharingSourceTitle : ""
    readonly property string sharingParticipantId: (appController && appController.callSharingParticipantId) ? appController.callSharingParticipantId : ""
    readonly property var videoHub: (appController && appController.callVideoHub) ? appController.callVideoHub : null
    readonly property var mediaDevices: (appController && appController.mediaDevices) ? appController.mediaDevices : null
    property int videoStreamEpoch: 0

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

        readonly property string participantId: (participant && participant.id) ? String(participant.id) : ""
        readonly property bool speaking: Boolean(participant && participant.isSpeaking)
        readonly property bool muted: Boolean(participant && participant.isMuted)
        readonly property bool hasCamera: Boolean(participant && participant.hasCamera)
        readonly property bool hasLiveVideo: {
            void root.videoStreamEpoch
            return Boolean(root.videoHub && participantId.length > 0 && root.videoHub.hasActiveFrame(participantId, false))
        }
        property string attachedParticipantId: ""

        function syncVideoSink() {
            if (attachedParticipantId === participantId) {
                return
            }
            if (root.videoHub && attachedParticipantId.length > 0) {
                root.videoHub.detachSink(attachedParticipantId, false, tileVideoOut.videoSink)
            }
            attachedParticipantId = participantId
            if (root.videoHub && attachedParticipantId.length > 0) {
                root.videoHub.attachSink(attachedParticipantId, false, tileVideoOut.videoSink)
            }
        }

        Component.onCompleted: syncVideoSink()
        onParticipantIdChanged: syncVideoSink()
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
            border.color: ClarityTokens.success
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

    // Top Stage Header: Room name + elapsed timer chip (left), Sharing pill (center), Back to chat (right)
    Item {
        id: topBar
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: ClarityTokens.space_s16
        height: 40
        z: 20

        // Top-left live call chip
        Rectangle {
            objectName: "callStageTopChip"
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            height: 36
            width: topChipRow.implicitWidth + ClarityTokens.space_s24
            radius: ClarityTokens.radius_capsule
            color: ClarityTokens.surfaceHud
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.10)

            Row {
                id: topChipRow
                anchors.centerIn: parent
                spacing: ClarityTokens.space_s8

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 8
                    height: 8
                    radius: 4
                    color: ClarityTokens.success
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: (root.appController && root.appController.callRoomTitle) ? root.appController.callRoomTitle : ""
                    color: "#F2F4F6"
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                }

                Text {
                    objectName: "callStageElapsedText"
                    anchors.verticalCenter: parent.verticalCenter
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

        // Top-right "Back to chat" minimize button
        Rectangle {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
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

    // Center Stage Area (Grid | Speaker | Share focus)
    Item {
        id: stageArea
        anchors.top: topBar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hudCapsule.top
        anchors.margins: ClarityTokens.space_s20

        // 1. GRID LAYOUT (16:9 tiles arranged by Rust compute_call_grid_columns)
        Grid {
            id: callGrid
            objectName: "callStageGrid"
            visible: root.layoutMode === "grid"
            anchors.centerIn: parent
            columns: Math.max(1, root.gridColumns)
            columnSpacing: ClarityTokens.space_s12
            rowSpacing: ClarityTokens.space_s12

            readonly property int rowCount: Math.max(1, Math.ceil(root.participants.length / columns))
            readonly property real maxTileW: (stageArea.width - (columns - 1) * columnSpacing) / columns
            readonly property real maxTileH: (stageArea.height - (rowCount - 1) * rowSpacing) / rowCount
            readonly property real tileW: Math.floor(Math.max(180, Math.min(maxTileW, maxTileH * 16.0 / 9.0)))
            readonly property real tileH: Math.floor(tileW * 9.0 / 16.0)

            Repeater {
                model: root.participants

                CallTile {
                    required property var modelData
                    participant: modelData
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
                readonly property bool hasLiveShareVideo: {
                    void root.videoStreamEpoch
                    return Boolean(root.videoHub && root.sharingParticipantId.length > 0 &&
                                   root.videoHub.hasActiveFrame(root.sharingParticipantId, true))
                }
                property string attachedShareId: ""

                function syncShareSink() {
                    if (attachedShareId === root.sharingParticipantId) {
                        return
                    }
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.detachSink(attachedShareId, true, shareVideoOut.videoSink)
                    }
                    attachedShareId = root.sharingParticipantId
                    if (root.videoHub && attachedShareId.length > 0) {
                        root.videoHub.attachSink(attachedShareId, true, shareVideoOut.videoSink)
                    }
                }

                Component.onCompleted: syncShareSink()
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
                    visible: shareStageFrame.hasLiveShareVideo
                    fillMode: VideoOutput.PreserveAspectFit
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
                        text: qsTr("Screen share active")
                        color: "#F2F4F6"
                        font.pixelSize: ClarityTokens.fontSize_title + 2
                        font.weight: ClarityTokens.fontWeight_title
                    }

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: qsTr("Everyone in this call can see your shared screen")
                        color: "#A3ACB5"
                        font.pixelSize: ClarityTokens.fontSize_secondary
                    }
                }

                // Bottom-left presenter badge shown ONLY when viewing a live remote share stream
                Rectangle {
                    visible: shareStageFrame.hasLiveShareVideo && !root.isSharing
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
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.format(ClarityStrings.callsSharingStatus, {
                                title: root.sharingTitle.length > 0 ? root.sharingTitle : "Screen"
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
                        else if (root.layoutMode === "speaker" && root.isSharing) root.appController.setCallLayoutMode("share_focus")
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
