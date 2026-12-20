import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Alkemio.Clarity

// Inline Clarity Media Cards (Clarity §3.5):
// - Image: aspect-reserved frame (max 420x320, r10), hover expand glyph, click -> Lightbox
// - Video: stable aspect-reserved frame (never jumps on play), poster + play badge + duration chip,
//          inline QtMultimedia VideoOutput + scrubber, double-click/expand -> Lightbox
// - Audio / Voice: 300 px card, 36 px accent play/pause, interactive waveform/scrubber,
//                  elapsed/total duration (never raw MIME!), 1x/1.5x/2x speed chip
// - File: 300 px card, type-specific Lucide icon, middle-elided filename, "PDF · 1.2 MB", hover actions
Item {
    id: root

    property string mediaId: ""
    property string mediaKind: ""        // "image" | "video" | "audio" | "file"
    property string mediaSource: ""      // local/qrc/image:// URL
    property string previewSource: ""    // poster/thumbnail URL
    property string filename: ""
    property string friendlyLabel: ""
    property bool isVoiceNote: false
    property int mediaWidth: 0
    property int mediaHeight: 0
    property double sizeBytes: 0
    property double durationMs: 0
    property real maxCardWidth: ClarityTokens.layout_mediaMaxWidth
    property real maxCardHeight: ClarityTokens.layout_mediaMaxHeight
    property color cornerBackgroundColor: ClarityTokens.surfaceCanvas
    property color cardSurfaceColor: ClarityTokens.surfaceRaised

    signal openLightboxRequested()
    signal saveAsRequested()
    signal showInFolderRequested()
    signal openFileRequested()

    function computeReservedSize(rawW, rawH, maxW, maxH) {
        const w = rawW > 0 ? rawW : 320
        const h = rawH > 0 ? rawH : 200
        const scale = Math.min(1.0, Math.min(maxW / w, maxH / h))
        return Qt.size(Math.max(120, Math.round(w * scale)), Math.max(96, Math.round(h * scale)))
    }

    readonly property size visualSize: computeReservedSize(
        mediaWidth, mediaHeight,
        root.maxCardWidth,
        root.maxCardHeight
    )

    readonly property bool isVisualCard: mediaKind === "image" || mediaKind === "video"
    implicitWidth: isVisualCard ? visualSize.width : Math.min(300, root.maxCardWidth)
    implicitHeight: {
        if (mediaKind === "image") return visualSize.height
        if (mediaKind === "video") return visualSize.height
        if (mediaKind === "audio") return 76
        if (mediaKind === "file") return 64
        return 0
    }
    width: implicitWidth
    height: implicitHeight

    // -------------------------------------------------------------------------
    // 1. IMAGE CARD (Clarity §3.5: reserved aspect ratio, max 420x320, radius 10)
    //    Anti-aliased rounded corner frame + 1px overlay border (works on all GPUs & llvmpipe).
    // -------------------------------------------------------------------------
    Item {
        visible: root.mediaKind === "image"
        anchors.fill: parent
        clip: true

        Rectangle {
            anchors.fill: parent
            color: root.cardSurfaceColor
        }

        Image {
            id: cardImage
            anchors.fill: parent
            source: root.previewSource.length > 0 ? root.previewSource : root.mediaSource
            sourceSize.width: Math.max(256, root.visualSize.width * 2)
            sourceSize.height: Math.max(160, root.visualSize.height * 2)
            fillMode: Image.PreserveAspectFit
            smooth: true
            asynchronous: false
        }

        // Faint expand badge on hover
        Rectangle {
            visible: imgHover.hovered && cardImage.status === Image.Ready
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: ClarityTokens.space_s8
            width: 28
            height: 28
            radius: ClarityTokens.radius_r6
            color: ClarityTokens.surfaceHud
            z: 5

            ClarityIcon {
                anchors.centerIn: parent
                iconUrl: ClarityIcons.mediaMaximize
                size: 14
                color: "#FFFFFF"
            }
        }

        // Failure state with Retry
        ColumnLayout {
            visible: cardImage.status === Image.Error
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s8
            z: 5

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: ClarityStrings.mediaLoadError
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_secondary
            }

            ClarityButton {
                Layout.alignment: Qt.AlignHCenter
                variant: "secondary"
                implicitHeight: 28
                text: ClarityStrings.timelineRetry
                onClicked: {
                    const prev = cardImage.source
                    cardImage.source = ""
                    cardImage.source = prev
                }
            }
        }

        // True anti-aliased rounded-corner spandrel mask + 1px border on top of image pixels
        Canvas {
            anchors.fill: parent
            z: 10
            property color bgColor: root.cornerBackgroundColor
            property color borderColor: ClarityTokens.separator
            property real r: ClarityTokens.radius_r10
            onBgColorChanged: requestPaint()
            onBorderColorChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                const w = width, h = height
                ctx.clearRect(0, 0, w, h)
                ctx.fillStyle = bgColor
                ctx.beginPath()
                // Outer rect (clockwise)
                ctx.moveTo(0, 0)
                ctx.lineTo(w, 0)
                ctx.lineTo(w, h)
                ctx.lineTo(0, h)
                ctx.closePath()
                // Inner rounded rect (counter-clockwise -> punches exact rounded viewport)
                ctx.moveTo(r, 0)
                ctx.arcTo(0, 0, 0, h, r)
                ctx.arcTo(0, h, w, h, r)
                ctx.arcTo(w, h, w, 0, r)
                ctx.arcTo(w, 0, 0, 0, r)
                ctx.closePath()
                ctx.fill()

                // Crisp 1px rounded border on top
                ctx.strokeStyle = borderColor
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.moveTo(r, 0.5)
                ctx.arcTo(w - 0.5, 0.5, w - 0.5, h - 0.5, r)
                ctx.arcTo(w - 0.5, h - 0.5, 0.5, h - 0.5, r)
                ctx.arcTo(0.5, h - 0.5, 0.5, 0.5, r)
                ctx.arcTo(0.5, 0.5, w - 0.5, 0.5, r)
                ctx.closePath()
                ctx.stroke()
            }
        }

        HoverHandler { id: imgHover }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.openLightboxRequested()
        }
    }

    // -------------------------------------------------------------------------
    // 2. VIDEO CARD (Clarity §3.5: poster + play badge + duration chip, stable frame)
    //    Anti-aliased rounded corner frame + 1px overlay border on top of poster/VideoOutput.
    // -------------------------------------------------------------------------
    Item {
        id: videoCard
        visible: root.mediaKind === "video"
        anchors.fill: parent
        clip: true

        property bool playing: false

        MediaPlayer {
            id: inlineVideoPlayer
            source: (root.mediaKind === "video" && root.mediaSource.length > 0) ? root.mediaSource : ""
            videoOutput: inlineVideoOut
            audioOutput: AudioOutput { id: inlineVideoAudio }
            playbackRate: MediaPlaybackController.playbackSpeed
            onPlaybackStateChanged: {
                videoCard.playing = (playbackState === MediaPlayer.PlayingState)
                if (playbackState === MediaPlayer.StoppedState) {
                    MediaPlaybackController.releasePlayback(root.mediaId)
                }
            }
        }

        Connections {
            target: MediaPlaybackController
            function onStopOthersRequested(activeId) {
                if (activeId !== root.mediaId && videoCard.playing) {
                    inlineVideoPlayer.pause()
                    videoCard.playing = false
                }
            }
        }

        Rectangle {
            anchors.fill: parent
            color: ClarityTokens.surfaceStage
        }

        Image {
            anchors.fill: parent
            visible: !videoCard.playing
            source: root.previewSource
            fillMode: Image.PreserveAspectCrop
            opacity: 0.72
            smooth: true
        }

        VideoOutput {
            id: inlineVideoOut
            anchors.fill: parent
            visible: videoCard.playing
            fillMode: VideoOutput.PreserveAspectFit
        }

        // Centered Play badge when paused
        Rectangle {
            visible: !videoCard.playing
            anchors.centerIn: parent
            width: 48
            height: 48
            radius: 24
            color: ClarityTokens.surfaceHud
            z: 5

            ClarityIcon {
                anchors.centerIn: parent
                iconUrl: ClarityIcons.mediaPlay
                size: 20
                color: "#FFFFFF"
            }
        }

        // Expand-to-lightbox button top-right
        Rectangle {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: ClarityTokens.space_s8
            width: 28
            height: 28
            radius: ClarityTokens.radius_r6
            color: ClarityTokens.surfaceHud
            z: 5

            ClarityIcon {
                anchors.centerIn: parent
                iconUrl: ClarityIcons.mediaMaximize
                size: 14
                color: "#FFFFFF"
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openLightboxRequested()
            }
        }

        // Duration chip bottom-right (Clarity §3.5)
        Rectangle {
            visible: root.durationMs > 0 || inlineVideoPlayer.duration > 0
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: ClarityTokens.space_s8
            radius: ClarityTokens.radius_r6
            color: ClarityTokens.surfaceHud
            implicitHeight: 22
            implicitWidth: videoDurTxt.implicitWidth + ClarityTokens.space_s12
            z: 5

            Text {
                id: videoDurTxt
                anchors.centerIn: parent
                text: MediaPlaybackController.formatDuration(
                    inlineVideoPlayer.duration > 0 ? inlineVideoPlayer.duration : root.durationMs
                )
                color: "#FFFFFF"
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: Font.Medium
            }
        }

        // True anti-aliased rounded-corner spandrel mask + 1px border on top of video pixels
        Canvas {
            anchors.fill: parent
            z: 10
            property color bgColor: root.cornerBackgroundColor
            property color borderColor: ClarityTokens.separator
            property real r: ClarityTokens.radius_r10
            onBgColorChanged: requestPaint()
            onBorderColorChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d")
                const w = width, h = height
                ctx.clearRect(0, 0, w, h)
                ctx.fillStyle = bgColor
                ctx.beginPath()
                ctx.moveTo(0, 0)
                ctx.lineTo(w, 0)
                ctx.lineTo(w, h)
                ctx.lineTo(0, h)
                ctx.closePath()
                ctx.moveTo(r, 0)
                ctx.arcTo(0, 0, 0, h, r)
                ctx.arcTo(0, h, w, h, r)
                ctx.arcTo(w, h, w, 0, r)
                ctx.arcTo(w, 0, 0, 0, r)
                ctx.closePath()
                ctx.fill()

                ctx.strokeStyle = borderColor
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.moveTo(r, 0.5)
                ctx.arcTo(w - 0.5, 0.5, w - 0.5, h - 0.5, r)
                ctx.arcTo(w - 0.5, h - 0.5, 0.5, h - 0.5, r)
                ctx.arcTo(0.5, h - 0.5, 0.5, 0.5, r)
                ctx.arcTo(0.5, 0.5, w - 0.5, 0.5, r)
                ctx.closePath()
                ctx.stroke()
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                if (inlineVideoPlayer.source.toString().length === 0) {
                    root.openLightboxRequested()
                    return
                }
                if (videoCard.playing) {
                    inlineVideoPlayer.pause()
                } else {
                    MediaPlaybackController.claimPlayback(root.mediaId)
                    inlineVideoPlayer.play()
                }
            }
            onDoubleClicked: root.openLightboxRequested()
        }
    }

    // -------------------------------------------------------------------------
    // 3. VOICE / AUDIO CARD (Clarity §3.5: 300 px, 36 px play, waveform, 1x/1.5x/2x)
    // -------------------------------------------------------------------------
    ClarityCard {
        id: audioCard
        visible: root.mediaKind === "audio"
        anchors.fill: parent
        surfaceColor: root.cardSurfaceColor
        cornerRadius: ClarityTokens.radius_r10

        property bool playing: false
        property real simulatedProgress: 0.35 // visual progress when no local audio file is attached in demo

        readonly property double effectiveDuration: inlineAudioPlayer.duration > 0 ? inlineAudioPlayer.duration : root.durationMs
        readonly property double effectivePosition: inlineAudioPlayer.duration > 0
            ? inlineAudioPlayer.position
            : (playing ? Math.round(effectiveDuration * simulatedProgress) : 0)
        readonly property real progressFraction: effectiveDuration > 0
            ? Math.max(0.0, Math.min(1.0, effectivePosition / effectiveDuration))
            : 0.0

        MediaPlayer {
            id: inlineAudioPlayer
            source: (root.mediaKind === "audio" && root.mediaSource.length > 0) ? root.mediaSource : ""
            audioOutput: AudioOutput { id: inlineAudioOut }
            playbackRate: MediaPlaybackController.playbackSpeed
            onPlaybackStateChanged: {
                audioCard.playing = (playbackState === MediaPlayer.PlayingState)
                if (playbackState === MediaPlayer.StoppedState) {
                    MediaPlaybackController.releasePlayback(root.mediaId)
                }
            }
        }

        Connections {
            target: MediaPlaybackController
            function onStopOthersRequested(activeId) {
                if (activeId !== root.mediaId && audioCard.playing) {
                    inlineAudioPlayer.pause()
                    audioCard.playing = false
                }
            }
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: ClarityTokens.space_s12
            anchors.rightMargin: ClarityTokens.space_s12
            spacing: ClarityTokens.space_s12

            // 36 px circular accent Play/Pause button
            ClarityButton {
                objectName: "audioPlayButton"
                variant: "primary"
                implicitWidth: 36
                implicitHeight: 36
                cornerRadius: 18
                iconSource: audioCard.playing ? ClarityIcons.mediaPause : ClarityIcons.mediaPlay
                accessibleLabel: audioCard.playing ? "Pause" : "Play"
                onClicked: {
                    if (audioCard.playing) {
                        inlineAudioPlayer.pause()
                        audioCard.playing = false
                        MediaPlaybackController.releasePlayback(root.mediaId)
                    } else {
                        MediaPlaybackController.claimPlayback(root.mediaId)
                        if (inlineAudioPlayer.source.toString().length > 0) {
                            inlineAudioPlayer.play()
                        } else {
                            audioCard.playing = true
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s4

                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    Text {
                        objectName: "audioTitleText"
                        Layout.fillWidth: true
                        text: root.isVoiceNote
                              ? ClarityStrings.mediaVoiceMessage
                              : (root.filename.length > 0 ? root.filename : ClarityStrings.mediaAudioMessage)
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                        elide: Text.ElideMiddle
                    }

                    // 1x / 1.5x / 2x speed chip
                    ClarityPill {
                        objectName: "audioSpeedChip"
                        implicitHeight: 20
                        text: MediaPlaybackController.speedLabel(MediaPlaybackController.playbackSpeed)
                        selected: MediaPlaybackController.playbackSpeed > 1.01
                        accessibleLabel: "Playback speed " + text
                        onClicked: MediaPlaybackController.cycleSpeed()
                    }
                }

                // Interactive waveform / progress bar (24 bars)
                Item {
                    id: waveformTrack
                    Layout.fillWidth: true
                    Layout.preferredHeight: 18

                    readonly property var barHeights: [
                        0.35, 0.60, 0.85, 0.50, 0.95, 0.70, 0.40, 0.75,
                        1.00, 0.65, 0.45, 0.80, 0.55, 0.90, 0.60, 0.35,
                        0.70, 0.85, 0.50, 0.65, 0.40, 0.55, 0.35, 0.25
                    ]

                    Row {
                        anchors.fill: parent
                        spacing: 3

                        Repeater {
                            model: waveformTrack.barHeights.length

                            Rectangle {
                                required property int index
                                width: Math.max(2, (waveformTrack.width - (waveformTrack.barHeights.length - 1) * 3) / waveformTrack.barHeights.length)
                                height: Math.max(4, Math.round(waveformTrack.height * waveformTrack.barHeights[index]))
                                anchors.verticalCenter: parent.verticalCenter
                                radius: 1.5
                                color: ((index + 0.5) / waveformTrack.barHeights.length) <= audioCard.progressFraction
                                       ? ClarityTokens.accent
                                       : ClarityTokens.separator
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: (mouse) => {
                            const frac = Math.max(0.0, Math.min(1.0, mouse.x / Math.max(1, width)))
                            if (inlineAudioPlayer.duration > 0) {
                                inlineAudioPlayer.position = Math.round(inlineAudioPlayer.duration * frac)
                            } else {
                                audioCard.simulatedProgress = frac
                            }
                        }
                    }
                }

                // Elapsed / total duration subtitle (NEVER raw MIME type!)
                Text {
                    objectName: "audioDurationText"
                    text: audioCard.playing
                          ? (MediaPlaybackController.formatDuration(audioCard.effectivePosition) + " / " +
                             MediaPlaybackController.formatDuration(audioCard.effectiveDuration))
                          : MediaPlaybackController.formatDuration(audioCard.effectiveDuration)
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // 4. FILE CARD (Clarity §3.5: 300 px, type Lucide icon, middle-elided name, "PDF · 1.2 MB")
    // -------------------------------------------------------------------------
    ClarityCard {
        visible: root.mediaKind === "file"
        anchors.fill: parent
        surfaceColor: root.cardSurfaceColor
        cornerRadius: ClarityTokens.radius_r10

        HoverHandler { id: fileHover }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.openFileRequested()
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: ClarityTokens.space_s12
            anchors.rightMargin: ClarityTokens.space_s12
            spacing: ClarityTokens.space_s12

            Rectangle {
                Layout.preferredWidth: 38
                Layout.preferredHeight: 38
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceSelected

                ClarityIcon {
                    anchors.centerIn: parent
                    iconUrl: ClarityIcons.composerFile
                    size: 18
                    color: ClarityTokens.accent
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Text {
                    objectName: "fileCardTitle"
                    Layout.fillWidth: true
                    text: root.filename.length > 0 ? root.filename : ClarityStrings.composerAttachFile
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    elide: Text.ElideMiddle
                }

                Text {
                    objectName: "fileCardMeta"
                    Layout.fillWidth: true
                    text: {
                        const label = root.friendlyLabel.length > 0 ? root.friendlyLabel : ClarityStrings.composerAttachFile
                        const sz = MediaPlaybackController.formatFileSize(root.sizeBytes)
                        return sz.length > 0 ? (label + " · " + sz) : label
                    }
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    elide: Text.ElideRight
                }
            }

            Row {
                visible: fileHover.hovered
                spacing: ClarityTokens.space_s4

                ClarityButton {
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.mediaDownload
                    accessibleLabel: ClarityStrings.mediaSaveAs
                    onClicked: root.saveAsRequested()
                }

                ClarityButton {
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.mediaFolderOpen
                    accessibleLabel: ClarityStrings.mediaShowInFolder
                    onClicked: root.showInFolderRequested()
                }
            }
        }
    }
}
