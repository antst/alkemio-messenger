import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Anchored 300 px Tabbed Reactor Flyout (Clarity §3.6 & WP-UI2):
// - Fixed 300 px width; height = 44 px tab strip + clamped 3..8 rows * 40 px
// - Tabs: "All N" + one tab per emoji with count
// - Rows: 28 px avatar + display name ("You" for self) + emoji on trailing side in All tab only
// - Loading skeleton + error state ("Couldn't load reactions" + Retry)
ClarityFlyout {
    id: root

    // Array of { emoji: string, actorId: string, displayName: string, isSelf: bool, monogram: string, colorIndex: int }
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
        const out = [{ key: "all", label: "All", emoji: "", count: reactors.length }]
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

    readonly property int visibleRowCount: Math.max(3, Math.min(8, filteredReactors.length))
    readonly property int listHeight: visibleRowCount * 40

    width: 300
    height: 44 + listHeight + padding * 2 + 1
    padding: 0

    function openForPill(anchorItem, items, initialEmoji) {
        loadFailed = false
        loading = false
        reactors = items || []
        selectedTab = (initialEmoji && initialEmoji.length > 0) ? initialEmoji : "all"
        openAnchoredTo(anchorItem)
    }

    contentItem: ColumnLayout {
        spacing: 0

        // 44 px horizontal tab strip
        Flickable {
            Layout.fillWidth: true
            Layout.preferredHeight: 44
            contentWidth: tabRow.implicitWidth + Clarity.s16
            clip: true

            Row {
                id: tabRow
                x: Clarity.s8
                anchors.verticalCenter: parent.verticalCenter
                spacing: Clarity.s4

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
            color: Clarity.separator
        }

        // Loading / Error / Reactor Rows area (min 3 rows = 120 px, max 8 rows = 320 px)
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: root.listHeight

            // Loading skeleton (3 shimmer rows)
            Column {
                visible: root.loading
                anchors.fill: parent
                anchors.margins: Clarity.s8
                spacing: Clarity.s8

                Repeater {
                    model: 3
                    Row {
                        spacing: Clarity.s8
                        height: 32
                        Rectangle {
                            width: 28; height: 28; radius: 14
                            anchors.verticalCenter: parent.verticalCenter
                            color: Clarity.surfaceRaised
                        }
                        Rectangle {
                            width: 140; height: 12; radius: 6
                            anchors.verticalCenter: parent.verticalCenter
                            color: Clarity.surfaceRaised
                        }
                    }
                }
            }

            // Error state with Retry
            ColumnLayout {
                visible: !root.loading && root.loadFailed
                anchors.centerIn: parent
                spacing: Clarity.s8

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: "Couldn't load reactions"
                    color: Clarity.textSecondary
                    font.pixelSize: Clarity.fontBodySmallSize
                }

                ClarityButton {
                    Layout.alignment: Qt.AlignHCenter
                    variant: "secondary"
                    implicitHeight: 30
                    text: "Retry"
                    onClicked: root.retryRequested()
                }
            }

            // Reactor rows
            ListView {
                objectName: "reactorListView"
                visible: !root.loading && !root.loadFailed
                anchors.fill: parent
                clip: true
                model: root.filteredReactors

                delegate: Item {
                    required property var modelData
                    width: ListView.view.width
                    height: 40

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Clarity.s12
                        anchors.rightMargin: Clarity.s12
                        spacing: Clarity.s8

                        ClarityAvatar {
                            monogram: modelData.monogram || "?"
                            colorIndex: modelData.colorIndex || 0
                            size: Clarity.avatarCompact
                            ringColor: Clarity.surfaceOverlay
                        }

                        Text {
                            Layout.fillWidth: true
                            text: modelData.isSelf ? "You" : (modelData.displayName || Strings.headerUnknownPerson)
                            color: Clarity.textPrimary
                            font.pixelSize: Clarity.fontBodySmallSize
                            elide: Text.ElideRight
                        }

                        Text {
                            visible: root.selectedTab === "all"
                            text: modelData.emoji || ""
                            font.pixelSize: 15
                        }
                    }
                }
            }
        }
    }
}
