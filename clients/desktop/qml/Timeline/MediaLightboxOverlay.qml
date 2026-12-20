import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Alkemio.Clarity

// Full-window Alkemio Clarity Media Lightbox Overlay backed 100% by ClarityTokens/Strings/Icons.
Item {
    id: root

    property var items: []
    property int currentIndex: 0
    property bool open: false

    property real zoomScale: 1.0
    property real panX: 0
    property real panY: 0
    property bool hudVisible: true

    signal copyRequested(var item)
    signal saveAsRequested(var item)
    signal openWithRequested(var item)
    signal showInChatRequested(var item)

    readonly property var currentItem: (currentIndex >= 0 && currentIndex < items.length) ? items[currentIndex] : null
    readonly property bool isVideoItem: currentItem !== null && currentItem.mediaKind === "video"
    readonly property real intrinsicWidth: {
        if (!isVideoItem && mediaImage.implicitWidth > 0) return mediaImage.implicitWidth
        return (currentItem && currentItem.width > 0) ? currentItem.width : 800
    }
    readonly property real intrinsicHeight: {
        if (!isVideoItem && mediaImage.implicitHeight > 0) return mediaImage.implicitHeight
        return (currentItem && currentItem.height > 0) ? currentItem.height : 600
    }

    function computeFitScale(imgW, imgH, viewW, viewH) {
        if (imgW <= 0 || imgH <= 0 || viewW <= 0 || viewH <= 0) return 1.0
        const availW = Math.max(100, viewW - 80)
        const availH = Math.max(100, viewH - 140)
        return Math.min(1.0, Math.min(availW / imgW, availH / imgH))
    }

    readonly property real fitScale: computeFitScale(intrinsicWidth, intrinsicHeight, width, height)
    readonly property bool isZoomed: zoomScale > fitScale + 0.005

    function openAt(mediaList, startIndex) {
        items = mediaList || []
        currentIndex = Math.max(0, Math.min(startIndex || 0, Math.max(0, items.length - 1)))
        open = true
        resetToFit()
        wakeHud()
        forceActiveFocus()
    }

    function close() {
        lightboxVideoPlayer.stop()
        MediaPlaybackController.releasePlayback("lightbox-video")
        open = false
        hudTimer.stop()
    }

    function resetToFit() {
        zoomScale = fitScale
        panX = 0
        panY = 0
    }

    function setZoom(nextScale) {
        const clamped = Math.max(fitScale, Math.min(8.0, nextScale))
        zoomScale = clamped
        if (!isZoomed) {
            panX = 0
            panY = 0
        }
        wakeHud()
    }

    function toggleFitAndActual() {
        if (Math.abs(zoomScale - 1.0) < 0.02 || isZoomed) {
            resetToFit()
        } else {
            setZoom(1.0)
        }
    }

    function stepCarousel(delta) {
        if (items.length <= 1) return
        const next = currentIndex + delta
        if (next >= 0 && next < items.length) {
            currentIndex = next
            resetToFit()
            wakeHud()
        }
    }

    function wakeHud() {
        hudVisible = true
        hudTimer.restart()
    }

    anchors.fill: parent
    z: 200
    visible: open
    focus: open
    clip: true

    // Window-scoped Escape shortcut so Esc ALWAYS closes Lightbox even if a HUD button
    // or background composer TextArea held focus.
    Shortcut {
        sequence: StandardKey.Cancel
        enabled: root.open
        context: Qt.WindowShortcut
        onActivated: root.close()
    }

    onWidthChanged: if (open && !isZoomed) resetToFit()
    onHeightChanged: if (open && !isZoomed) resetToFit()

    Timer {
        id: hudTimer
        interval: ClarityTokens.motion_lightboxHudAutoHideMs
        repeat: false
        onTriggered: root.hudVisible = false
    }

    Keys.onPressed: (event) => {
        if (!root.open) return
        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Space) {
            root.close()
            event.accepted = true
        } else if (event.key === Qt.Key_Left) {
            root.stepCarousel(-1)
            event.accepted = true
        } else if (event.key === Qt.Key_Right) {
            root.stepCarousel(1)
            event.accepted = true
        } else if (event.modifiers & Qt.ControlModifier) {
            if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
                root.setZoom(root.zoomScale * 1.25)
                event.accepted = true
            } else if (event.key === Qt.Key_Minus) {
                root.setZoom(root.zoomScale / 1.25)
                event.accepted = true
            } else if (event.key === Qt.Key_0) {
                root.resetToFit()
                event.accepted = true
            } else if (event.key === Qt.Key_1) {
                root.setZoom(1.0)
                event.accepted = true
            } else if (event.key === Qt.Key_C && root.currentItem) {
                root.copyRequested(root.currentItem)
                event.accepted = true
            } else if (event.key === Qt.Key_S && root.currentItem) {
                root.saveAsRequested(root.currentItem)
                event.accepted = true
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(ClarityTokens.surfaceStage.r, ClarityTokens.surfaceStage.g, ClarityTokens.surfaceStage.b, 0.92)
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.isZoomed ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.ArrowCursor

        property real dragStartX: 0
        property real dragStartY: 0
        property real originPanX: 0
        property real originPanY: 0
        property bool dragged: false

        onPositionChanged: (mouse) => {
            root.wakeHud()
            if (pressed && root.isZoomed) {
                dragged = true
                root.panX = originPanX + (mouse.x - dragStartX)
                root.panY = originPanY + (mouse.y - dragStartY)
            }
        }

        onPressed: (mouse) => {
            dragged = false
            dragStartX = mouse.x
            dragStartY = mouse.y
            originPanX = root.panX
            originPanY = root.panY
        }

        onClicked: (mouse) => {
            if (dragged) return
            const p = mapToItem(mediaFrame, mouse.x, mouse.y)
            const insideImage = (p.x >= 0 && p.x <= mediaFrame.width && p.y >= 0 && p.y <= mediaFrame.height)
            if (!insideImage) {
                root.close()
            }
        }

        onDoubleClicked: root.toggleFitAndActual()

        onWheel: (wheel) => {
            if (wheel.modifiers & Qt.ControlModifier) {
                const factor = wheel.angleDelta.y > 0 ? 1.15 : (1.0 / 1.15)
                root.setZoom(root.zoomScale * factor)
                wheel.accepted = true
            }
        }
    }

    Item {
        id: mediaFrame
        objectName: "lightboxMediaFrame"
        z: 1
        width: root.intrinsicWidth * root.zoomScale
        height: root.intrinsicHeight * root.zoomScale
        x: (root.width - width) / 2 + root.panX
        y: (root.height - height) / 2 + root.panY

        MediaPlayer {
            id: lightboxVideoPlayer
            source: (root.open && root.isVideoItem && root.currentItem && root.currentItem.source)
                    ? root.currentItem.source : ""
            videoOutput: lightboxVideoOut
            audioOutput: AudioOutput {}
            playbackRate: MediaPlaybackController.playbackSpeed
        }

        VideoOutput {
            id: lightboxVideoOut
            anchors.fill: parent
            visible: root.isVideoItem
            fillMode: VideoOutput.PreserveAspectFit
        }

        Image {
            id: mediaImage
            anchors.fill: parent
            visible: !root.isVideoItem
            source: (!root.isVideoItem && root.currentItem && root.currentItem.source) ? root.currentItem.source : ""
            fillMode: Image.PreserveAspectFit
            smooth: true
            asynchronous: true
            onStatusChanged: {
                if (status === Image.Ready && !root.isZoomed) {
                    root.resetToFit()
                }
            }
        }

        Rectangle {
            visible: !root.isVideoItem && mediaImage.status === Image.Error
            anchors.centerIn: parent
            width: 280
            height: 120
            radius: ClarityTokens.radius_r14
            color: ClarityTokens.surfaceHud

            Text {
                anchors.centerIn: parent
                text: ClarityStrings.mediaLoadError
                color: "#FFFFFF"
                font.pixelSize: ClarityTokens.fontSize_bodySmall
            }
        }
    }

    // Edge carousel chevrons (with circular surfaceHud pill so they remain legible over bright zoomed images)
    Rectangle {
        objectName: "lightboxPrevBtn"
        z: 10
        visible: root.hudVisible && root.currentIndex > 0
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: ClarityTokens.space_s16
        width: 40
        height: 40
        radius: 20
        color: ClarityTokens.surfaceHud

        ClarityButton {
            anchors.fill: parent
            variant: "icon"
            onDarkSurface: true
            implicitWidth: 40
            implicitHeight: 40
            cornerRadius: 20
            iconSource: ClarityIcons.actionChevronLeft
            accessibleLabel: ClarityStrings.mediaPrevious
            onClicked: root.stepCarousel(-1)
        }
    }

    Rectangle {
        objectName: "lightboxNextBtn"
        z: 10
        visible: root.hudVisible && root.currentIndex + 1 < root.items.length
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.rightMargin: ClarityTokens.space_s16
        width: 40
        height: 40
        radius: 20
        color: ClarityTokens.surfaceHud

        ClarityButton {
            anchors.fill: parent
            variant: "icon"
            onDarkSurface: true
            implicitWidth: 40
            implicitHeight: 40
            cornerRadius: 20
            iconSource: ClarityIcons.actionChevronRight
            accessibleLabel: ClarityStrings.mediaNext
            onClicked: root.stepCarousel(1)
        }
    }

    // Top-left HUD capsule
    Rectangle {
        objectName: "lightboxSenderHud"
        z: 10
        visible: root.hudVisible && root.currentItem !== null
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.margins: ClarityTokens.space_s16
        radius: height / 2
        color: ClarityTokens.surfaceHud
        implicitHeight: 40
        implicitWidth: senderHudRow.implicitWidth + ClarityTokens.space_s20

        Row {
            id: senderHudRow
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s8

            ClarityAvatar {
                anchors.verticalCenter: parent.verticalCenter
                monogram: root.currentItem ? (root.currentItem.senderMonogram || "?") : "?"
                colorIndex: root.currentItem ? (root.currentItem.senderColorIndex || 0) : 0
                size: ClarityTokens.avatar_compact
                ringColor: ClarityTokens.surfaceStage
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                Text {
                    text: root.currentItem ? (root.currentItem.senderName || ClarityStrings.headerUnknownPerson) : ""
                    color: "#FFFFFF"
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    font.weight: Font.DemiBold
                }
                Text {
                    text: root.currentItem ? (root.currentItem.dateText || "") : ""
                    color: Qt.rgba(1, 1, 1, 0.72)
                    font.pixelSize: ClarityTokens.fontSize_caption
                }
            }
        }
    }

    // Top-right HUD capsule with real Lucide SVGs
    Rectangle {
        objectName: "lightboxControlsHud"
        z: 10
        visible: root.hudVisible
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: ClarityTokens.space_s16
        radius: height / 2
        color: ClarityTokens.surfaceHud
        implicitHeight: 40
        implicitWidth: controlsHudRow.implicitWidth + ClarityTokens.space_s16

        Row {
            id: controlsHudRow
            anchors.centerIn: parent
            spacing: ClarityTokens.space_s4

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconSource: ClarityIcons.mediaZoomOut
                accessibleLabel: ClarityStrings.mediaZoomOut
                onClicked: root.setZoom(root.zoomScale / 1.25)
            }

            Text {
                objectName: "lightboxScaleLabel"
                anchors.verticalCenter: parent.verticalCenter
                text: Math.round(root.zoomScale * 100) + "%"
                color: "#FFFFFF"
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: Font.Medium
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconSource: ClarityIcons.mediaZoomIn
                accessibleLabel: ClarityStrings.mediaZoomIn
                onClicked: root.setZoom(root.zoomScale * 1.25)
            }

            ClarityButton {
                variant: "ghost"
                onDarkSurface: true
                implicitHeight: 28
                text: ClarityStrings.mediaFit
                onClicked: root.resetToFit()
            }

            ClarityButton {
                variant: "ghost"
                onDarkSurface: true
                implicitHeight: 28
                text: ClarityStrings.mediaActualSize
                onClicked: root.setZoom(1.0)
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconSource: ClarityIcons.messageCopy
                accessibleLabel: ClarityStrings.mediaCopyImage
                onClicked: if (root.currentItem) root.copyRequested(root.currentItem)
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconSource: ClarityIcons.mediaDownload
                accessibleLabel: ClarityStrings.mediaSaveAs
                onClicked: if (root.currentItem) root.saveAsRequested(root.currentItem)
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconSource: ClarityIcons.actionClose
                accessibleLabel: ClarityStrings.inspectorClose
                onClicked: root.close()
            }
        }
    }

    // Bottom-center video playback controls + position counter pill
    Column {
        objectName: "lightboxBottomHud"
        z: 10
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottomMargin: ClarityTokens.space_s20
        spacing: ClarityTokens.space_s8

        Rectangle {
            visible: root.hudVisible && root.isVideoItem
            anchors.horizontalCenter: parent.horizontalCenter
            radius: height / 2
            color: ClarityTokens.surfaceHud
            implicitHeight: 40
            implicitWidth: 380

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    variant: "icon"
                    onDarkSurface: true
                    iconSource: lightboxVideoPlayer.playbackState === MediaPlayer.PlayingState
                                ? ClarityIcons.mediaPause : ClarityIcons.mediaPlay
                    accessibleLabel: lightboxVideoPlayer.playbackState === MediaPlayer.PlayingState ? "Pause" : "Play"
                    onClicked: {
                        if (lightboxVideoPlayer.playbackState === MediaPlayer.PlayingState) {
                            lightboxVideoPlayer.pause()
                        } else {
                            MediaPlaybackController.claimPlayback("lightbox-video")
                            lightboxVideoPlayer.play()
                        }
                    }
                }

                Slider {
                    Layout.fillWidth: true
                    from: 0
                    to: Math.max(1, lightboxVideoPlayer.duration)
                    value: lightboxVideoPlayer.position
                    onMoved: lightboxVideoPlayer.position = Math.round(value)
                }

                Text {
                    text: MediaPlaybackController.formatDuration(lightboxVideoPlayer.position) + " / " +
                          MediaPlaybackController.formatDuration(lightboxVideoPlayer.duration)
                    color: "#FFFFFF"
                    font.pixelSize: ClarityTokens.fontSize_caption
                }

                ClarityButton {
                    variant: "ghost"
                    onDarkSurface: true
                    implicitHeight: 26
                    text: MediaPlaybackController.speedLabel(MediaPlaybackController.playbackSpeed)
                    onClicked: MediaPlaybackController.cycleSpeed()
                }
            }
        }

        Rectangle {
            objectName: "lightboxCounterPill"
            visible: root.hudVisible && root.items.length > 0
            anchors.horizontalCenter: parent.horizontalCenter
            radius: height / 2
            color: ClarityTokens.surfaceHud
            implicitHeight: 30
            implicitWidth: counterTxt.implicitWidth + ClarityTokens.space_s20

            Text {
                id: counterTxt
                anchors.centerIn: parent
                text: ClarityStrings.format(ClarityStrings.mediaPositionCounter, {
                    index: root.currentIndex + 1,
                    total: root.items.length
                })
                color: "#FFFFFF"
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
            }
        }
    }
}
