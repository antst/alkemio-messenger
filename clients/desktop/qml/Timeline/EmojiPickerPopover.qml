import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Full 2,295-emoji Rust Catalog Emoji Picker Popover (ADR-0013 / Slice 6 / WP-UI6):
// - Backed 100% by Rust `emoji_categories()`, `emojis_in_category()`, `search_emojis()`, and
//   `top_reaction_emojis` recents. Zero hardcoded emoji grids.
ClarityFlyout {
    id: root

    property var appController: null
    property string selectedCategory: "Recent"
    property string searchQuery: ""
    property var categories: []
    property var displayedEmojis: []

    signal emojiSelected(string emoji)

    width: 336
    preferredPlacement: 1

    function openPicker(anchorItem) {
        searchField.text = ""
        searchQuery = ""
        refreshCategories()
        refreshEmojis()
        openAnchoredTo(anchorItem)
        searchField.forceActiveFocus()
    }

    function refreshCategories() {
        const list = ["Recent"]
        if (appController && typeof appController.emojiCategories === "function") {
            const rustCats = appController.emojiCategories()
            for (let i = 0; i < rustCats.length; ++i) list.push(rustCats[i])
        }
        categories = list
        if (list.indexOf(selectedCategory) < 0) selectedCategory = "Recent"
    }

    function refreshEmojis() {
        if (!appController) {
            displayedEmojis = []
            return
        }
        if (searchQuery.trim().length > 0 && typeof appController.searchEmojis === "function") {
            displayedEmojis = appController.searchEmojis(searchQuery.trim(), 64)
            return
        }
        if (selectedCategory === "Recent") {
            const top = appController.topReactionEmojis || []
            const out = []
            for (let i = 0; i < top.length; ++i) {
                out.push({ emoji: top[i], name: top[i], shortcode: "" })
            }
            // Append first Smileys & Emotion entries right beneath recents for a rich initial grid
            if (typeof appController.emojisInCategory === "function" && categories.length > 1) {
                const more = appController.emojisInCategory(categories[1])
                for (let j = 0; j < Math.min(42, more.length); ++j) {
                    if (top.indexOf(more[j].emoji) < 0) out.push(more[j])
                }
            }
            displayedEmojis = out
            return
        }
        if (typeof appController.emojisInCategory === "function") {
            displayedEmojis = appController.emojisInCategory(selectedCategory)
        }
    }

    function categoryIconEmoji(cat) {
        if (cat === "Recent") return "🕒"
        if (cat.indexOf("Smileys") === 0) return "😀"
        if (cat.indexOf("People") === 0) return "👋"
        if (cat.indexOf("Animals") === 0) return "🌿"
        if (cat.indexOf("Food") === 0) return "☕"
        if (cat.indexOf("Travel") === 0) return "✈️"
        if (cat.indexOf("Activities") === 0) return "🎉"
        if (cat.indexOf("Objects") === 0) return "💡"
        if (cat.indexOf("Symbols") === 0) return "❤️"
        if (cat.indexOf("Flags") === 0) return "🏳️"
        return "⭐"
    }

    ColumnLayout {
        width: parent.width
        spacing: ClarityTokens.space_s8

        // Search input
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 34
            radius: ClarityTokens.radius_r10
            color: ClarityTokens.surfaceRaised
            border.width: searchField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
            border.color: searchField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s8
                anchors.rightMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.actionSearch
                    size: 14
                    color: ClarityTokens.textTertiary
                }

                TextInput {
                    id: searchField
                    objectName: "emojiSearchField"
                    Layout.fillWidth: true
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    clip: true
                    Accessible.name: ClarityStrings.a11yChooseEmoji
                    onTextChanged: {
                        root.searchQuery = text
                        root.refreshEmojis()
                    }

                    Text {
                        visible: searchField.text.length === 0
                        text: ClarityStrings.chatlistSearchPlaceholder
                        color: ClarityTokens.textTertiary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                    }
                }
            }
        }

        // Category tab strip
        Flickable {
            visible: root.searchQuery.trim().length === 0
            Layout.fillWidth: true
            Layout.preferredHeight: 30
            contentWidth: catRow.implicitWidth
            clip: true

            Row {
                id: catRow
                spacing: ClarityTokens.space_s2

                Repeater {
                    model: root.categories

                    ClarityButton {
                        required property string modelData
                        variant: "icon"
                        isEmoji: true
                        active: root.selectedCategory === modelData
                        implicitWidth: 30
                        implicitHeight: 28
                        cornerRadius: ClarityTokens.radius_r6
                        text: root.categoryIconEmoji(modelData)
                        accessibleLabel: modelData
                        onClicked: {
                            root.selectedCategory = modelData
                            root.refreshEmojis()
                        }
                    }
                }
            }
        }

        // Active category label
        Text {
            text: root.searchQuery.trim().length > 0
                  ? (root.displayedEmojis.length + " results")
                  : root.selectedCategory
            color: ClarityTokens.textSecondary
            font.pixelSize: ClarityTokens.fontSize_caption
            font.weight: ClarityTokens.fontWeight_caption
        }

        // Scrollable 8-column Emoji Grid
        GridView {
            id: emojiGrid
            objectName: "emojiPickerGrid"
            Layout.fillWidth: true
            Layout.preferredHeight: 216
            clip: true
            cellWidth: Math.floor(width / 8)
            cellHeight: 36
            model: root.displayedEmojis

            delegate: Item {
                required property var modelData
                width: emojiGrid.cellWidth
                height: emojiGrid.cellHeight

                ClarityButton {
                    anchors.centerIn: parent
                    variant: "icon"
                    isEmoji: true
                    implicitWidth: 34
                    implicitHeight: 34
                    cornerRadius: ClarityTokens.radius_r6
                    text: modelData.emoji || ""
                    accessibleLabel: modelData.name || modelData.emoji || ""
                    onClicked: {
                        root.emojiSelected(modelData.emoji || "")
                        root.close()
                    }
                }
            }
        }
    }
}
