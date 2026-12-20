import QtQuick 6.8
import QtQuick.Controls

// Anchored flyout primitive (Clarity §7.3 & §8.1): clamped >= 8 px inside the window.
Popup {
    id: root

    property real edgeMargin: 8
    property real anchorGap: 6
    property bool alignLeading: false
    property int preferredPlacement: 0 // 0=below, 1=above

    parent: Overlay.overlay
    modal: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    padding: ClarityTokens.space_s12

    function clampPosition(rawX, rawY, popupW, popupH, winW, winH) {
        const maxX = Math.max(edgeMargin, winW - popupW - edgeMargin)
        const maxY = Math.max(edgeMargin, winH - popupH - edgeMargin)
        return Qt.point(
            Math.max(edgeMargin, Math.min(rawX, maxX)),
            Math.max(edgeMargin, Math.min(rawY, maxY))
        )
    }

    function openAnchoredTo(anchorItem) {
        if (!anchorItem || !Overlay.overlay) {
            open()
            return
        }
        const winW = Overlay.overlay.width
        const winH = Overlay.overlay.height
        const topLeft = anchorItem.mapToItem(Overlay.overlay, 0, 0)
        const popW = width > 0 ? width : implicitWidth
        const popH = height > 0 ? height : implicitHeight

        const targetX = alignLeading ? topLeft.x : (topLeft.x + (anchorItem.width - popW) / 2)
        let targetY = topLeft.y + anchorItem.height + anchorGap

        if (preferredPlacement === 1 || (targetY + popH + edgeMargin > winH && topLeft.y - popH - anchorGap >= edgeMargin)) {
            targetY = topLeft.y - popH - anchorGap
        }

        const clamped = clampPosition(targetX, targetY, popW, popH, winW, winH)
        x = clamped.x
        y = clamped.y
        open()
    }

    background: ClarityCard {
        surfaceColor: ClarityTokens.surfaceOverlay
        cornerRadius: ClarityTokens.radius_r14
        elevation: 2
    }
}
