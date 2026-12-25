import QtQuick 6.8
import QtQuick.Controls
import Alkemio.Clarity
import Alkemio.SpellCheck

// Reusable OS Spellcheck Attachment + Right-Click Suggestions Menu for prose TextArea / TextEdit.
// - Non-mutating QSyntaxHighlighter (SpellCheckUnderline only; zero Yjs/document mutation).
// - Right-clicking a misspelled word opens up to 5 OS spelling suggestions + "Add to dictionary".
// - Pass `replaceHandler: (start, end, replacement) => ...` for CRDT-backed editors (e.g. MemoEditorView).
Item {
    id: root
    anchors.fill: parent
    z: 20

    property var target: parent
    property bool enabled: true
    property bool persistAddedWords: true
    property var replaceHandler: null

    readonly property alias attachment: spell
    readonly property alias contextMenu: spellMenu
    readonly property bool available: spell.available

    property string activeWord: ""
    property int activeStart: 0
    property int activeEnd: 0
    property var activeSuggestions: []

    SpellCheckAttachment {
        id: spell
        textDocument: (root.target && root.target.textDocument) ? root.target.textDocument : null
        enabled: root.enabled
        underlineColor: ClarityTokens.danger
    }

    function openMenuAtPosition(pos, popupX, popupY) {
        if (!root.enabled || !spell.available || !root.target) return false
        const hit = spell.misspelledWordAt(pos)
        if (!hit || !hit.valid) return false
        root.activeWord = String(hit.word || "")
        root.activeStart = Number(hit.start || 0)
        root.activeEnd = Number(hit.end || 0)
        root.activeSuggestions = hit.suggestions ? hit.suggestions : []
        spellMenu.popup(popupX, popupY)
        return true
    }

    function openMenuAt(x, y) {
        if (!root.enabled || !spell.available || !root.target ||
            typeof root.target.positionAt !== "function") {
            return false
        }
        const pos = root.target.positionAt(x, y)
        if (typeof root.target.positionToRectangle === "function") {
            const rect = root.target.positionToRectangle(pos)
            if (x > rect.x + rect.width + 14 || y > rect.y + rect.height + 8 || y < rect.y - 6) {
                return false
            }
        }
        return openMenuAtPosition(pos, x, y)
    }

    function applySuggestion(replacement) {
        if (!root.target || root.activeEnd <= root.activeStart) return false
        const start = root.activeStart
        const end = root.activeEnd
        if (typeof root.replaceHandler === "function") {
            root.replaceHandler(start, end, replacement)
            return true
        }
        root.target.forceActiveFocus()
        if (spell.replaceRange(start, end, replacement)) {
            root.target.cursorPosition = Math.min(start + replacement.length, root.target.length)
            return true
        }
        return false
    }

    TapHandler {
        acceptedButtons: Qt.RightButton
        enabled: root.enabled && spell.available
        onTapped: (eventPoint) => {
            root.openMenuAt(eventPoint.position.x, eventPoint.position.y)
        }
    }

    Menu {
        id: spellMenu
        objectName: "claritySpellCheckMenu"
        padding: ClarityTokens.space_s4

        background: Rectangle {
            implicitWidth: 210
            radius: ClarityTokens.radius_r10
            color: ClarityTokens.surfaceRaised
            border.width: 1
            border.color: ClarityTokens.separator
        }

        MenuItem {
            id: sugg0
            objectName: "spellSuggestionItem_0"
            visible: root.activeSuggestions.length > 0
            height: visible ? implicitHeight : 0
            text: visible ? String(root.activeSuggestions[0]) : ""
            onTriggered: root.applySuggestion(text)
            contentItem: Text {
                textFormat: Text.PlainText
                text: sugg0.text
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
        MenuItem {
            id: sugg1
            objectName: "spellSuggestionItem_1"
            visible: root.activeSuggestions.length > 1
            height: visible ? implicitHeight : 0
            text: visible ? String(root.activeSuggestions[1]) : ""
            onTriggered: root.applySuggestion(text)
            contentItem: Text {
                textFormat: Text.PlainText
                text: sugg1.text
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
        MenuItem {
            id: sugg2
            objectName: "spellSuggestionItem_2"
            visible: root.activeSuggestions.length > 2
            height: visible ? implicitHeight : 0
            text: visible ? String(root.activeSuggestions[2]) : ""
            onTriggered: root.applySuggestion(text)
            contentItem: Text {
                textFormat: Text.PlainText
                text: sugg2.text
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
        MenuItem {
            id: sugg3
            objectName: "spellSuggestionItem_3"
            visible: root.activeSuggestions.length > 3
            height: visible ? implicitHeight : 0
            text: visible ? String(root.activeSuggestions[3]) : ""
            onTriggered: root.applySuggestion(text)
            contentItem: Text {
                textFormat: Text.PlainText
                text: sugg3.text
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
        MenuItem {
            id: sugg4
            objectName: "spellSuggestionItem_4"
            visible: root.activeSuggestions.length > 4
            height: visible ? implicitHeight : 0
            text: visible ? String(root.activeSuggestions[4]) : ""
            onTriggered: root.applySuggestion(text)
            contentItem: Text {
                textFormat: Text.PlainText
                text: sugg4.text
                color: ClarityTokens.textPrimary
                font.pixelSize: ClarityTokens.fontSize_secondary
                font.weight: Font.Medium
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }

        MenuSeparator {
            visible: root.activeSuggestions.length > 0
            height: visible ? implicitHeight : 0
            contentItem: Rectangle {
                implicitHeight: 1
                color: ClarityTokens.separator
            }
        }

        MenuItem {
            id: addToDictItem
            objectName: "spellAddToDictItem"
            visible: root.activeWord.length > 0
            height: visible ? implicitHeight : 0
            text: qsTr("Add to dictionary")
            onTriggered: {
                if (root.activeWord.length > 0) {
                    spell.addToDictionary(root.activeWord, root.persistAddedWords)
                }
            }
            contentItem: Text {
                textFormat: Text.PlainText
                text: addToDictItem.text
                color: ClarityTokens.accentText
                font.pixelSize: ClarityTokens.fontSize_secondary
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }
    }
}
