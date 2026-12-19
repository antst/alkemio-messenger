import QtQuick
import QtQuick.Controls

// Anchored flyout primitive (Clarity §7.3 & §8.1):
// Popup hosted in Overlay.overlay, positioned from an anchor rect with explicit size,
// guaranteed to remain at least `edgeMargin` (8 px) inside the window on all four sides.
Popup {
    id: root

    property real edgeMargin: 8
    property int preferredPlacement: 0 // 0=below, 1=above, 2=trailing, 3=leading

    parent: Overlay.overlay
    modal: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    padding: Clarity.s12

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

        let targetX = topLeft.x + (anchorItem.width - popW) / 2
        let targetY = topLeft.y + anchorItem.height + Clarity.s8

        // Flip above if placing below would clip the bottom edge.
        if (preferredPlacement === 1 || (targetY + popH + edgeMargin > winH && topLeft.y - popH - Clarity.s8 >= edgeMargin)) {
            targetY = topLeft.y - popH - Clarity.s8
        }

        const clamped = clampPosition(targetX, targetY, popW, popH, winW, winH)
        x = clamped.x
        y = clamped.y
        open()
    }

    background: ClarityCard {
        surfaceColor: Clarity.surfaceOverlay
        cornerRadius: Clarity.r14
        elevation: 2
    }
}
