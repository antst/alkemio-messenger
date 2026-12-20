import QtQuick 6.8

// CountBadge & unread dot backed by `ClarityTokens` (`textOnAccent` for unmuted, grey for muted).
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
    color: muted ? ClarityTokens.textTertiary : ClarityTokens.accent

    Text {
        id: label
        visible: !root.dotOnly
        anchors.centerIn: parent
        text: root.displayText
        color: root.muted ? "#FFFFFF" : ClarityTokens.textOnAccent
        font.pixelSize: ClarityTokens.fontSize_badge
        font.weight: ClarityTokens.fontWeight_badge
    }
}
