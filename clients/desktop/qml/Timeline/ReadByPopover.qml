import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Telegram-style Group "Read by" anchored popover (100% local SQLite — zero network calls).
// Dynamic height fits 1–8 readers without scrolling and scrolls smoothly beyond 8.
ClarityFlyout {
    id: root

    property var readers: []
    property string targetMessageId: ""
    readonly property bool pointerInside: flyoutHover.hovered

    width: 248
    alignLeading: true
    preferredPlacement: 1

    function openForReaders(anchorItem, messageId, readerList) {
        targetMessageId = messageId || ""
        readers = readerList || []
        const count = readers.length
        const headerH = 26
        const bodyH = count === 0 ? 36 : Math.min(8, count) * 38
        // Always set explicit height BEFORE openAnchoredTo so Qt 6 flyout clamping is exact.
        root.height = headerH + bodyH + ClarityTokens.space_s24 + ClarityTokens.space_s8
        root.openAnchoredTo(anchorItem)
    }

    HoverHandler {
        id: flyoutHover
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: ClarityTokens.space_s8

        RowLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s8

            ClarityIcon {
                iconUrl: ClarityIcons.actionCheckDouble
                size: 14
                color: ClarityTokens.accent
            }

            Text {
                objectName: "readByHeaderTitle"
                Layout.fillWidth: true
                text: ClarityStrings.format(ClarityStrings.timelineReadByTitle, { count: root.readers.length })
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: Clarity.hairline(Screen.devicePixelRatio)
            color: ClarityTokens.separator
        }

        Text {
            objectName: "readByEmptyLabel"
            visible: root.readers.length === 0
            Layout.fillWidth: true
            Layout.preferredHeight: 32
            verticalAlignment: Text.AlignVCenter
            text: ClarityStrings.timelineReadByEmpty
            color: ClarityTokens.textSecondary
            font.pixelSize: ClarityTokens.fontSize_secondary
            wrapMode: Text.Wrap
        }

        ListView {
            id: readerListView
            objectName: "readByListView"
            visible: root.readers.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(8, root.readers.length) * 38
            clip: true
            interactive: root.readers.length > 8
            model: root.readers

            delegate: Item {
                required property var modelData
                width: readerListView.width
                height: 38

                RowLayout {
                    anchors.fill: parent
                    spacing: ClarityTokens.space_s8

                    ClarityAvatar {
                        size: 24
                        mxcUri: modelData.avatarMxc || ""
                        monogram: modelData.avatarMonogram || "?"
                        colorIndex: modelData.avatarColorIndex !== undefined ? modelData.avatarColorIndex : 0
                        ringColor: ClarityTokens.surfaceOverlay
                    }

                    Text {
                        Layout.fillWidth: true
                        text: modelData.displayName || ClarityStrings.headerUnknownPerson
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: Boolean(modelData.timeText && modelData.timeText.length > 0)
                        text: modelData.timeText || ""
                        color: ClarityTokens.textTertiary
                        font.pixelSize: ClarityTokens.fontSize_caption
                    }
                }
            }
        }
    }
}
