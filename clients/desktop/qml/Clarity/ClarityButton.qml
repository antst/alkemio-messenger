import QtQuick 6.8
import QtQuick.Controls

// Bespoke Clarity button backed 100% by `ClarityTokens` and `ClarityIcons`.
AbstractButton {
    id: root

    property string variant: "secondary" // "primary" | "secondary" | "ghost" | "link" | "danger" | "icon"
    property string iconSource: ""
    property string accessibleLabel: text
    property bool active: false
    property bool onDarkSurface: false
    property bool destructive: false
    property bool isEmoji: false
    property bool alignLeft: false
    property int cornerRadius: variant === "icon" ? ClarityTokens.radius_r6 : ClarityTokens.radius_r10

    implicitHeight: variant === "primary" ? 44 : (variant === "icon" ? 32 : 34)
    implicitWidth: variant === "icon" ? 32 : Math.max(76, contentRow.implicitWidth + ClarityTokens.space_s24)
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true

    Accessible.role: Accessible.Button
    Accessible.name: accessibleLabel.length > 0 ? accessibleLabel : text

    readonly property color fillColor: !enabled
        ? ((variant === "icon" || variant === "ghost" || variant === "link")
            ? "transparent"
            : (variant === "primary" ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceRaised))
        : (variant === "primary"
            ? (down ? Qt.darker(ClarityTokens.accent, 1.12) : (hovered ? Qt.darker(ClarityTokens.accent, 1.05) : ClarityTokens.accent))
            : (variant === "danger"
                ? (down ? Qt.darker(ClarityTokens.danger, 1.12) : (hovered ? Qt.darker(ClarityTokens.danger, 1.05) : ClarityTokens.danger))
                : (variant === "secondary"
                    ? (active
                        ? ClarityTokens.surfaceSelected
                        : (down ? ClarityTokens.surfacePressed : (hovered ? ClarityTokens.surfaceHover : ClarityTokens.surfaceRaised)))
                    : (active ? ClarityTokens.surfaceSelected : (down ? ClarityTokens.surfacePressed : (hovered ? ClarityTokens.surfaceHover : "transparent"))))))

    readonly property color labelColor: !enabled
        ? ClarityTokens.textTertiary
        : (onDarkSurface
            ? "#FFFFFF"
            : ((variant === "primary" || variant === "danger")
                ? ClarityTokens.textOnAccent
                : (destructive
                    ? ClarityTokens.danger
                    : (variant === "link"
                        ? ClarityTokens.textSecondary
                        : (active ? ClarityTokens.accentText : ClarityTokens.textPrimary)))))

    background: Rectangle {
        radius: root.cornerRadius
        color: root.fillColor
        border.width: root.activeFocus ? 2 : ((root.variant === "secondary" || (!root.enabled && root.variant === "primary")) ? (root.active ? 1 : Clarity.hairline(Screen.devicePixelRatio)) : 0)
        border.color: (root.activeFocus || (root.variant === "secondary" && root.active)) ? ClarityTokens.accent : ClarityTokens.separator

        Behavior on color {
            enabled: Clarity.fastMs > 0
            ColorAnimation { duration: Clarity.fastMs }
        }
    }

    contentItem: Item {
        implicitWidth: contentRow.implicitWidth
        implicitHeight: contentRow.implicitHeight

        Row {
            id: contentRow
            anchors.verticalCenter: parent.verticalCenter
            anchors.horizontalCenter: root.alignLeft ? undefined : parent.horizontalCenter
            anchors.left: root.alignLeft ? parent.left : undefined
            anchors.leftMargin: root.alignLeft ? ClarityTokens.space_s8 : 0
            spacing: ClarityTokens.space_s8

            ClarityIcon {
                visible: root.iconSource.length > 0
                anchors.verticalCenter: parent.verticalCenter
                iconUrl: root.iconSource
                color: root.labelColor
                size: root.variant === "icon" ? 16 : 15
            }

            Text {
                visible: root.text.length > 0
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.text
                color: root.labelColor
                font.family: root.isEmoji ? "Noto Color Emoji" : Qt.application.font.family
                font.pixelSize: root.isEmoji ? 16 : (root.variant === "primary" ? ClarityTokens.fontSize_body : ClarityTokens.fontSize_bodySmall)
                font.weight: (root.variant === "primary" || root.active) ? Font.DemiBold : Font.Medium
            }
        }
    }
}
