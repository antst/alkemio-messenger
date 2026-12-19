import QtQuick

// CountBadge & unread dot (Clarity §2.4 & §3.4: accent for unmuted, grey for muted).
Rectangle {
    id: root

    property int count: 0
    property bool muted: false
    property bool dotOnly: false
    property string customText: ""

    readonly property string displayText: customText.length > 0
                                          ? customText
                                          : (count > 99 ? "99+" : String(count))

    visible: dotOnly || count > 0 || customText.length > 0
    implicitHeight: dotOnly ? 9 : 18
    implicitWidth: dotOnly ? 9 : Math.max(18, label.implicitWidth + 10)
    radius: height / 2
    color: muted ? Clarity.textTertiary : Clarity.accent

    Text {
        id: label
        visible: !root.dotOnly
        anchors.centerIn: parent
        text: root.displayText
        color: root.muted ? "#FFFFFF" : Clarity.textOnAccent
        font.pixelSize: Clarity.fontBadgeSize
        font.weight: Font.DemiBold
    }
}
