import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Full-window Alkemio Clarity Media Lightbox Overlay (Clarity §3.7, §7.3 & WP-UI2):
// - Window overlay (NOT a dialog/sheet) over 92% `surfaceStage`
// - Opens at Fit scale (never upscaled past 100% for small images)
// - Double-click toggles Fit <-> 100%, Ctrl+scroll / Ctrl++ / Ctrl+- / Ctrl+0 / Ctrl+1 up to 800%
// - Drag-pan when zoomed, Left/Right carousel, Esc/Space/backdrop-click close
// - Auto-hiding `surfaceHud` capsules (2.5s inactivity)
Item {
    id: root

    // Array of { source: url/string, width: int, height: int, senderName: string, senderMonogram: string, senderColorIndex: int, dateText: string, caption: string }
    property var items: []
    property int currentIndex: 0
    property bool open: false

    // Zoom & pan state
    property real zoomScale: 1.0
    property real panX: 0
    property real panY: 0
    property bool hudVisible: true

    signal copyRequested(var item)
    signal saveAsRequested(var item)
    signal openWithRequested(var item)
    signal showInChatRequested(var item)

    readonly property var currentItem: (currentIndex >= 0 && currentIndex < items.length) ? items[currentIndex] : null
    readonly property real intrinsicWidth: {
        if (mediaImage.implicitWidth > 0) return mediaImage.implicitWidth
        return (currentItem && currentItem.width > 0) ? currentItem.width : 800
    }
    readonly property real intrinsicHeight: {
        if (mediaImage.implicitHeight > 0) return mediaImage.implicitHeight
        return (currentItem && currentItem.height > 0) ? currentItem.height : 600
    }

    function computeFitScale(imgW, imgH, viewW, viewH) {
        if (imgW <= 0 || imgH <= 0 || viewW <= 0 || viewH <= 0) return 1.0
        const availW = Math.max(100, viewW - 80)
        const availH = Math.max(100, viewH - 140)
        // Never upscale small images past 100% (Clarity §3.7)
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

    onWidthChanged: if (open && !isZoomed) resetToFit()
    onHeightChanged: if (open && !isZoomed) resetToFit()

    Timer {
        id: hudTimer
        interval: 2500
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

    // 92% dark stage backdrop
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(Clarity.surfaceStage.r, Clarity.surfaceStage.g, Clarity.surfaceStage.b, 0.92)
    }

    // Backdrop click-to-close + pointer wake + Ctrl-scroll zoom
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
            // Close only when clicking outside the displayed image rect.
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

    // Media canvas
    Item {
        id: mediaFrame
        width: root.intrinsicWidth * root.zoomScale
        height: root.intrinsicHeight * root.zoomScale
        x: (root.width - width) / 2 + root.panX
        y: (root.height - height) / 2 + root.panY

        Image {
            id: mediaImage
            anchors.fill: parent
            source: root.currentItem && root.currentItem.source ? root.currentItem.source : ""
            fillMode: Image.PreserveAspectFit
            smooth: true
            asynchronous: true
            onStatusChanged: {
                if (status === Image.Ready && !root.isZoomed) {
                    root.resetToFit()
                }
            }
        }

        // Fallback failure state
        Rectangle {
            visible: mediaImage.status === Image.Error
            anchors.centerIn: parent
            width: 280
            height: 120
            radius: Clarity.r14
            color: Clarity.surfaceHud

            Text {
                anchors.centerIn: parent
                text: "Couldn't load this image"
                color: "#FFFFFF"
                font.pixelSize: Clarity.fontBodySmallSize
            }
        }
    }

    // Top-left HUD capsule: sender avatar, name, date
    Rectangle {
        visible: root.hudVisible && root.currentItem !== null
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.margins: Clarity.s16
        radius: height / 2
        color: Clarity.surfaceHud
        implicitHeight: 40
        implicitWidth: senderHudRow.implicitWidth + Clarity.s20

        Row {
            id: senderHudRow
            anchors.centerIn: parent
            spacing: Clarity.s8

            ClarityAvatar {
                anchors.verticalCenter: parent.verticalCenter
                monogram: root.currentItem ? (root.currentItem.senderMonogram || "?") : "?"
                colorIndex: root.currentItem ? (root.currentItem.senderColorIndex || 0) : 0
                size: Clarity.avatarCompact
                ringColor: Clarity.surfaceStage
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                Text {
                    text: root.currentItem ? (root.currentItem.senderName || Strings.headerUnknownPerson) : ""
                    color: "#FFFFFF"
                    font.pixelSize: Clarity.fontBodySmallSize
                    font.weight: Font.DemiBold
                }
                Text {
                    text: root.currentItem ? (root.currentItem.dateText || "") : ""
                    color: Qt.rgba(1, 1, 1, 0.72)
                    font.pixelSize: Clarity.fontCaptionSize
                }
            }
        }
    }

    // Top-right HUD capsule: -, Fit, 100%, +, pixel scale, Copy, Save As, Open With…, Close
    Rectangle {
        visible: root.hudVisible
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: Clarity.s16
        radius: height / 2
        color: Clarity.surfaceHud
        implicitHeight: 40
        implicitWidth: controlsHudRow.implicitWidth + Clarity.s16

        Row {
            id: controlsHudRow
            anchors.centerIn: parent
            spacing: Clarity.s4

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                text: "−"
                accessibleLabel: "Zoom out"
                onClicked: root.setZoom(root.zoomScale / 1.25)
            }

            Text {
                objectName: "lightboxScaleLabel"
                anchors.verticalCenter: parent.verticalCenter
                text: Math.round(root.zoomScale * 100) + "%"
                color: "#FFFFFF"
                font.pixelSize: Clarity.fontCaptionSize
                font.weight: Font.Medium
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                text: "+"
                accessibleLabel: "Zoom in"
                onClicked: root.setZoom(root.zoomScale * 1.25)
            }

            ClarityButton {
                variant: "ghost"
                onDarkSurface: true
                implicitHeight: 28
                text: "Fit"
                onClicked: root.resetToFit()
            }

            ClarityButton {
                variant: "ghost"
                onDarkSurface: true
                implicitHeight: 28
                text: "100%"
                onClicked: root.setZoom(1.0)
            }

            ClarityButton {
                variant: "ghost"
                onDarkSurface: true
                implicitHeight: 28
                text: "Save As…"
                onClicked: if (root.currentItem) root.saveAsRequested(root.currentItem)
            }

            ClarityButton {
                variant: "icon"
                onDarkSurface: true
                iconName: "x"
                accessibleLabel: Strings.inspectorClose
                onClicked: root.close()
            }
        }
    }

    // Bottom-center HUD capsule: "3 of 27"
    Rectangle {
        objectName: "lightboxCounterPill"
        visible: root.hudVisible && root.items.length > 0
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottomMargin: Clarity.s20
        radius: height / 2
        color: Clarity.surfaceHud
        implicitHeight: 30
        implicitWidth: counterTxt.implicitWidth + Clarity.s20

        Text {
            id: counterTxt
            anchors.centerIn: parent
            text: (root.currentIndex + 1) + " of " + root.items.length
            color: "#FFFFFF"
            font.pixelSize: Clarity.fontSecondarySize
            font.weight: Font.Medium
        }
    }
}
