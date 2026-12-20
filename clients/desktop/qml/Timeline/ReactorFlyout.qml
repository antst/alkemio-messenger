import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Anchored 300 px Tabbed Reactor Flyout backed 100% by ClarityTokens/Strings/Icons.
ClarityFlyout {
    id: root

    property var reactors: []
    property string selectedTab: "all"
    property bool loading: false
    property bool loadFailed: false

    signal retryRequested()

    readonly property var emojiTabs: {
        const counts = {}
        const order = []
        for (let i = 0; i < reactors.length; ++i) {
            const k = reactors[i].emoji
            if (!counts[k]) {
                counts[k] = 0
                order.push(k)
            }
            counts[k] += 1
        }
        const out = [{ key: "all", label: ClarityStrings.timelineReactionsAll, emoji: "", count: reactors.length }]
        for (let j = 0; j < order.length; ++j) {
            out.push({ key: order[j], label: "", emoji: order[j], count: counts[order[j]] })
        }
        return out
    }

    readonly property var filteredReactors: {
        if (selectedTab === "all") return reactors
        const out = []
        for (let i = 0; i < reactors.length; ++i) {
            if (reactors[i].emoji === selectedTab) out.push(reactors[i])
        }
        return out
    }

    readonly property int visibleRowCount: Math.max(
        ClarityTokens.layout_reactionPopoverMinRows,
        Math.min(ClarityTokens.layout_reactionPopoverMaxRows, filteredReactors.length)
    )
    readonly property int listHeight: visibleRowCount * ClarityTokens.layout_reactionPopoverRowHeight

    width: ClarityTokens.layout_reactionPopoverWidth
    height: ClarityTokens.layout_reactionPopoverTabHeight + listHeight + padding * 2 + 1
    padding: 0
    alignLeading: true
    anchorGap: 6

    function openForPill(anchorItem, items, initialEmoji) {
        loadFailed = false
        loading = false
        reactors = items || []
        selectedTab = (initialEmoji && initialEmoji.length > 0) ? initialEmoji : "all"
        openAnchoredTo(anchorItem)
    }

    contentItem: ColumnLayout {
        spacing: 0

        Flickable {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_reactionPopoverTabHeight
            contentWidth: tabRow.implicitWidth + ClarityTokens.space_s16
            clip: true

            Row {
                id: tabRow
                x: ClarityTokens.space_s8
                anchors.verticalCenter: parent.verticalCenter
                spacing: ClarityTokens.space_s4

                Repeater {
                    model: root.emojiTabs

                    ClarityPill {
                        required property var modelData
                        text: modelData.label
                        emoji: modelData.emoji
                        badgeCount: modelData.count
                        selected: root.selectedTab === modelData.key
                        accessibleLabel: (modelData.label.length > 0 ? modelData.label : modelData.emoji) + " " + modelData.count
                        onClicked: root.selectedTab = modelData.key
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Clarity.hairline(Screen.devicePixelRatio)
            color: ClarityTokens.separator
        }

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.listHeight

            Column {
                visible: root.loading
                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s8

                Repeater {
                    model: ClarityTokens.layout_reactionPopoverMinRows
                    Row {
                        spacing: ClarityTokens.space_s8
                        height: 32
                        Rectangle {
                            width: ClarityTokens.avatar_compact
                            height: ClarityTokens.avatar_compact
                            radius: width / 2
                            anchors.verticalCenter: parent.verticalCenter
                            color: ClarityTokens.surfaceRaised
                        }
                        Rectangle {
                            width: 140
                            height: 12
                            radius: ClarityTokens.radius_r6
                            anchors.verticalCenter: parent.verticalCenter
                            color: ClarityTokens.surfaceRaised
                        }
                    }
                }
            }

            ColumnLayout {
                visible: !root.loading && root.loadFailed
                anchors.centerIn: parent
                spacing: ClarityTokens.space_s8

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: ClarityStrings.timelineReactionsLoadError
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                }

                ClarityButton {
                    Layout.alignment: Qt.AlignHCenter
                    variant: "secondary"
                    implicitHeight: 30
                    text: ClarityStrings.timelineRetry
                    onClicked: root.retryRequested()
                }
            }

            ListView {
                objectName: "reactorListView"
                visible: !root.loading && !root.loadFailed
                anchors.fill: parent
                clip: true
                model: root.filteredReactors

                delegate: Item {
                    required property var modelData
                    width: ListView.view.width
                    height: ClarityTokens.layout_reactionPopoverRowHeight

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s12
                        spacing: ClarityTokens.space_s8

                        ClarityAvatar {
                            monogram: modelData.monogram || "?"
                            colorIndex: modelData.colorIndex || 0
                            size: ClarityTokens.avatar_compact
                            ringColor: ClarityTokens.surfaceOverlay
                        }

                        Text {
                            Layout.fillWidth: true
                            text: modelData.isSelf
                                  ? ClarityStrings.callsLocalYou
                                  : (modelData.displayName || ClarityStrings.headerUnknownPerson)
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            elide: Text.ElideRight
                        }

                        Text {
                            visible: root.selectedTab === "all"
                            text: modelData.emoji || ""
                            font.family: "Noto Color Emoji"
                            font.pixelSize: 15
                        }
                    }
                }
            }
        }
    }
}
