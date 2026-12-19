import QtQuick
import QtQuick.Controls

// Bespoke Clarity button (variants: "primary" | "secondary" | "ghost" | "danger" | "icon")
// Always exposes Accessible.role and Accessible.name (Clarity §8.1 a11y gate).
AbstractButton {
    id: root

    property string variant: "secondary"
    property string iconName: ""
    property string iconSource: ""
    property string accessibleLabel: text
    property bool active: false
    property bool onDarkSurface: false
    property int cornerRadius: variant === "icon" ? Clarity.r6 : Clarity.r10

    implicitHeight: variant === "primary" ? 44 : (variant === "icon" ? 32 : 34)
    implicitWidth: variant === "icon" ? 32 : Math.max(76, contentRow.implicitWidth + Clarity.s24)
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true

    Accessible.role: Accessible.Button
    Accessible.name: accessibleLabel.length > 0 ? accessibleLabel : iconName

    readonly property color fillColor: !enabled
        ? Clarity.surfaceRaised
        : (variant === "primary"
            ? (down ? Qt.darker(Clarity.accent, 1.12) : (hovered ? Qt.darker(Clarity.accent, 1.05) : Clarity.accent))
            : (variant === "danger"
                ? (down ? Qt.darker(Clarity.danger, 1.12) : (hovered ? Qt.darker(Clarity.danger, 1.05) : Clarity.danger))
                : (variant === "secondary"
                    ? (down ? Clarity.surfacePressed : (hovered ? Clarity.surfaceHover : Clarity.surfaceRaised))
                    : (active ? Clarity.surfaceSelected : (down ? Clarity.surfacePressed : (hovered ? Clarity.surfaceHover : "transparent"))))))

    readonly property color labelColor: !enabled
        ? Clarity.textTertiary
        : (onDarkSurface
            ? "#FFFFFF"
            : ((variant === "primary" || variant === "danger")
                ? Clarity.textOnAccent
                : (variant === "link"
                    ? Clarity.textSecondary
                    : (active ? Clarity.accent : Clarity.textPrimary))))

    background: Rectangle {
        radius: root.cornerRadius
        color: root.fillColor
        border.width: root.activeFocus ? 2 : (root.variant === "secondary" ? Clarity.hairline(Screen.devicePixelRatio) : 0)
        border.color: root.activeFocus ? Clarity.accent : Clarity.separator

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
            anchors.centerIn: parent
            spacing: Clarity.s8

            ClarityIcon {
                visible: root.iconName.length > 0 || root.iconSource.length > 0
                anchors.verticalCenter: parent.verticalCenter
                name: root.iconName
                svgSource: root.iconSource
                color: root.labelColor
                size: root.variant === "icon" ? 16 : 15
            }

            Text {
                visible: root.text.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.text
                color: root.labelColor
                font.pixelSize: root.variant === "primary" ? Clarity.fontBodySize : Clarity.fontBodySmallSize
                font.weight: root.variant === "primary" ? Font.DemiBold : Font.Medium
            }
        }
    }
}
