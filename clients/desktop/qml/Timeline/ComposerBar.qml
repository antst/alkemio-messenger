import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Unified Clarity ComposerBar (Clarity §3.8):
// - Shared between main chat and thread inspector
// - 44 px Reply / Edit strip with 3 px leading accent bar + Cancel (Esc)
// - Attachment staging tray
// - Caret-triggered `@` mention flyout with keyboard selection
// - Symmetric 12 px insets, radius-14 raised field, 1.5 px accent focus ring, circular Send button
Rectangle {
    id: root

    property var appController: null
    property string placeholderText: ClarityStrings.composerPlaceholderChat
    property var stagedAttachments: []

    readonly property bool isReplying: appController && appController.replyingToMessageId.length > 0
    readonly property bool isEditing: appController && appController.editingMessageId.length > 0
    readonly property bool hasContextStrip: isReplying || isEditing

    signal attachFileRequested()
    signal attachMediaRequested()

    function focusInput() {
        composerField.forceActiveFocus()
    }

    function sendCurrent() {
        const txt = composerField.text.trim()
        if (txt.length === 0 || !appController) return
        appController.submitComposerText(txt)
        composerField.clear()
        mentionFlyout.close()
        shortcodeFlyout.close()
    }

    function openEmojiPickerForQa() {
        emojiPicker.openPicker(emojiBtn)
    }

    function triggerMentionForQa(sampleText) {
        composerField.text = sampleText
        composerField.cursorPosition = composerField.text.length
        updateInlineAutocompletes()
    }

    function updateInlineAutocompletes() {
        if (!root.appController) return
        const pos = composerField.cursorPosition
        const before = composerField.text.slice(0, pos)

        // 1. Rust @mention query & candidate ranking
        if (typeof root.appController.trailingMentionSuggestions === "function") {
            const mRes = root.appController.trailingMentionSuggestions(before, 8)
            if (mRes && mRes.hasQuery && mRes.candidates && mRes.candidates.length > 0) {
                mentionFlyout.startByte = mRes.startByte || 0
                mentionFlyout.candidates = mRes.candidates
                mentionFlyout.selectedIndex = 0
                mentionFlyout.height = Math.min(280, mRes.candidates.length * 38 + ClarityTokens.space_s24)
                shortcodeFlyout.close()
                mentionFlyout.openAnchoredTo(composerPillFrame)
                return
            }
        }
        if (mentionFlyout.opened) mentionFlyout.close()

        // 2. Rust :shortcode: emoji autocomplete
        if (typeof root.appController.trailingEmojiShortcode === "function") {
            const eRes = root.appController.trailingEmojiShortcode(before)
            if (eRes && eRes.hasQuery && eRes.matches && eRes.matches.length > 0) {
                shortcodeFlyout.matches = eRes.matches
                shortcodeFlyout.selectedIndex = 0
                shortcodeFlyout.height = Math.min(280, eRes.matches.length * 36 + ClarityTokens.space_s24)
                shortcodeFlyout.openAnchoredTo(composerPillFrame)
                return
            }
        }
        if (shortcodeFlyout.opened) shortcodeFlyout.close()
    }

    function commitMention(candidate) {
        if (!root.appController || !candidate) return
        const pos = composerField.cursorPosition
        composerField.text = root.appController.applyMentionSuggestion(
            composerField.text, pos, candidate.insertLabel || candidate.displayName || "", mentionFlyout.startByte)
        composerField.cursorPosition = composerField.text.length
        mentionFlyout.close()
        composerField.forceActiveFocus()
    }

    function commitShortcode(entry) {
        if (!root.appController || !entry) return
        const pos = composerField.cursorPosition
        composerField.text = root.appController.applyEmojiShortcode(
            composerField.text, pos, entry.emoji || "")
        composerField.cursorPosition = composerField.text.length
        shortcodeFlyout.close()
        composerField.forceActiveFocus()
    }

    Connections {
        target: root.appController
        function onComposerActionChanged() {
            if (root.isEditing && root.appController.editingInitialText.length > 0) {
                composerField.text = root.appController.editingInitialText
                composerField.cursorPosition = composerField.text.length
                composerField.forceActiveFocus()
            } else if (root.isReplying) {
                composerField.forceActiveFocus()
            }
        }
        function onComposerTextChanged() {
            if (!root.appController) return
            const next = root.appController.composerText || ""
            if (composerField.text !== next) {
                composerField.text = next
                composerField.cursorPosition = composerField.text.length
            }
        }
    }

    Component.onCompleted: {
        if (root.appController && root.appController.composerText) {
            composerField.text = root.appController.composerText
        }
    }

    color: ClarityTokens.surfaceCanvas
    implicitHeight: barCol.implicitHeight
    height: implicitHeight

    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Clarity.hairline(Screen.devicePixelRatio)
        color: ClarityTokens.separator
    }

    ColumnLayout {
        id: barCol
        anchors.fill: parent
        spacing: 0

        // Reply / Edit context strip (44 px with 3 px leading accent bar, Clarity §3.8)
        Item {
            objectName: "composerContextStrip"
            visible: root.hasContextStrip
            Layout.fillWidth: true
            Layout.preferredHeight: 44

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s12

                Rectangle {
                    Layout.preferredWidth: 3
                    Layout.preferredHeight: 28
                    radius: 1.5
                    color: ClarityTokens.accent
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Text {
                        objectName: "composerContextTitle"
                        text: root.isEditing
                              ? ClarityStrings.timelineEditMessage
                              : ClarityStrings.format(ClarityStrings.timelineReplyTo, {
                                    name: root.appController ? root.appController.replyingToSender : ""
                                })
                        color: ClarityTokens.accent
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.DemiBold
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.isEditing
                              ? (root.appController ? root.appController.editingInitialText : "")
                              : (root.appController ? root.appController.replyingToSnippet : "")
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                    }
                }

                ClarityButton {
                    objectName: "composerCancelActionBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.signinCancel
                    onClicked: {
                        if (root.appController) root.appController.cancelComposerAction()
                    }
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // Attachment staging tray (Clarity §3.8)
        Flow {
            visible: root.stagedAttachments && root.stagedAttachments.length > 0
            Layout.fillWidth: true
            Layout.margins: ClarityTokens.space_s12
            Layout.bottomMargin: 0
            spacing: ClarityTokens.space_s8

            Repeater {
                model: root.stagedAttachments

                Rectangle {
                    required property int index
                    required property var modelData
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                    implicitHeight: 32
                    implicitWidth: attRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: attRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s8

                        ClarityIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            iconUrl: ClarityIcons.composerFile
                            size: 14
                            color: ClarityTokens.accent
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.label || modelData.filename || ""
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_secondary
                        }
                    }
                }
            }
        }

        // Main input row (fluid 100% pane width inside 20 px horizontal padding; outer Attach & Send)
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: ClarityTokens.space_s12
            Layout.bottomMargin: ClarityTokens.space_s12
            Layout.leftMargin: ClarityTokens.layout_timelineHorizontalPadding
            Layout.rightMargin: ClarityTokens.layout_timelineHorizontalPadding
            spacing: ClarityTokens.space_s8

            ClarityButton {
                id: attachBtn
                variant: "icon"
                iconSource: ClarityIcons.actionPlus
                accessibleLabel: ClarityStrings.a11yAttachFile
                onClicked: attachMenu.openAnchoredTo(attachBtn)
            }

            Rectangle {
                id: composerPillFrame
                Layout.fillWidth: true
                Layout.minimumHeight: 36
                Layout.preferredHeight: Math.min(180, Math.max(36, composerField.contentHeight + ClarityTokens.space_s16))
                radius: ClarityTokens.radius_r14
                color: ClarityTokens.surfaceRaised
                border.width: composerField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                border.color: composerField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s8
                    spacing: ClarityTokens.space_s4

                    ScrollView {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        clip: true

                        TextArea {
                            id: composerField
                            objectName: "composerTextArea"
                            placeholderText: root.placeholderText
                            color: ClarityTokens.textPrimary
                            placeholderTextColor: ClarityTokens.textTertiary
                            font.pixelSize: ClarityTokens.fontSize_body
                            wrapMode: TextEdit.Wrap
                            background: null
                            topPadding: 8
                            bottomPadding: 8
                            leftPadding: 0
                            rightPadding: 0
                            Accessible.role: Accessible.EditableText
                            Accessible.name: ClarityStrings.a11yMessageComposer

                            ClaritySpellCheck {
                                objectName: "composerSpellCheck"
                                target: composerField
                            }

                            onTextChanged: {
                                if (root.appController && typeof root.appController.composerText !== "undefined" &&
                                    root.appController.composerText !== text) {
                                    root.appController.composerText = text
                                }
                                root.updateInlineAutocompletes()
                            }

                            Keys.onPressed: (event) => {
                                if (mentionFlyout.opened) {
                                    if (event.key === Qt.Key_Down) {
                                        mentionFlyout.selectedIndex = Math.min(mentionFlyout.candidates.length - 1, mentionFlyout.selectedIndex + 1)
                                        event.accepted = true
                                        return
                                    } else if (event.key === Qt.Key_Up) {
                                        mentionFlyout.selectedIndex = Math.max(0, mentionFlyout.selectedIndex - 1)
                                        event.accepted = true
                                        return
                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        if (mentionFlyout.selectedIndex >= 0 && mentionFlyout.selectedIndex < mentionFlyout.candidates.length) {
                                            root.commitMention(mentionFlyout.candidates[mentionFlyout.selectedIndex])
                                            event.accepted = true
                                            return
                                        }
                                    }
                                }
                                if (shortcodeFlyout.opened) {
                                    if (event.key === Qt.Key_Down) {
                                        shortcodeFlyout.selectedIndex = Math.min(shortcodeFlyout.matches.length - 1, shortcodeFlyout.selectedIndex + 1)
                                        event.accepted = true
                                        return
                                    } else if (event.key === Qt.Key_Up) {
                                        shortcodeFlyout.selectedIndex = Math.max(0, shortcodeFlyout.selectedIndex - 1)
                                        event.accepted = true
                                        return
                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        if (shortcodeFlyout.selectedIndex >= 0 && shortcodeFlyout.selectedIndex < shortcodeFlyout.matches.length) {
                                            root.commitShortcode(shortcodeFlyout.matches[shortcodeFlyout.selectedIndex])
                                            event.accepted = true
                                            return
                                        }
                                    }
                                }
                                if (event.key === Qt.Key_Escape) {
                                    if (mentionFlyout.opened) {
                                        mentionFlyout.close()
                                        event.accepted = true
                                    } else if (shortcodeFlyout.opened) {
                                        shortcodeFlyout.close()
                                        event.accepted = true
                                    } else if (root.hasContextStrip && root.appController) {
                                        root.appController.cancelComposerAction()
                                        event.accepted = true
                                    }
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    const modifierMode = root.appController && root.appController.sendKeyBehavior === "modifier_enter"
                                    const hasModifier = Boolean(event.modifiers & (Qt.ControlModifier | Qt.MetaModifier))
                                    const hasShift = Boolean(event.modifiers & Qt.ShiftModifier)
                                    if (modifierMode ? hasModifier : !hasShift) {
                                        root.sendCurrent()
                                        event.accepted = true
                                    }
                                }
                            }
                        }
                    }

                    ClarityButton {
                        id: emojiBtn
                        objectName: "composerEmojiButton"
                        variant: "icon"
                        implicitWidth: 28
                        implicitHeight: 28
                        iconSource: ClarityIcons.composerEmoji
                        accessibleLabel: ClarityStrings.a11yChooseEmoji
                        onClicked: emojiPicker.openPicker(emojiBtn)
                    }
                }
            }

            ClarityButton {
                id: sendBtn
                objectName: "composerSendButton"
                variant: "primary"
                implicitWidth: 32
                implicitHeight: 32
                cornerRadius: 16
                enabled: composerField.text.trim().length > 0
                iconSource: ClarityIcons.composerSend
                accessibleLabel: ClarityStrings.a11ySendMessage
                onClicked: root.sendCurrent()
            }
        }
    }

    // Attach menu flyout
    ClarityFlyout {
        id: attachMenu
        width: 190
        preferredPlacement: 1

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s4

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.composerImage
                text: ClarityStrings.composerAttachPhotoVideo
                onClicked: {
                    attachMenu.close()
                    root.attachMediaRequested()
                }
            }

            ClarityButton {
                Layout.fillWidth: true
                variant: "ghost"
                implicitHeight: 32
                iconSource: ClarityIcons.composerFile
                text: ClarityStrings.composerAttachFile
                onClicked: {
                    attachMenu.close()
                    root.attachFileRequested()
                }
            }
        }
    }

    // Caret-anchored `@` mention autocomplete backed by Rust `rank_mention_candidates` (Slice 6)
    ClarityFlyout {
        id: mentionFlyout
        objectName: "composerMentionFlyout"
        width: 300
        alignLeading: true
        preferredPlacement: 1

        property int startByte: 0
        property var candidates: []
        property int selectedIndex: 0

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s2

            Repeater {
                model: mentionFlyout.candidates

                Rectangle {
                    required property int index
                    required property var modelData
                    readonly property bool isHighlighted: index === mentionFlyout.selectedIndex || mItemArea.containsMouse

                    Layout.fillWidth: true
                    implicitHeight: 36
                    radius: ClarityTokens.radius_r6
                    color: isHighlighted ? ClarityTokens.surfaceSelected : "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        ClarityAvatar {
                            visible: !modelData.isRoom
                            size: 24
                            mxcUri: modelData.avatarMxc || ""
                            monogram: modelData.avatarMonogram || "?"
                            colorIndex: modelData.avatarColorIndex || 0
                            ringColor: isHighlighted ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceOverlay
                        }

                        ClarityIcon {
                            visible: Boolean(modelData.isRoom)
                            iconUrl: ClarityIcons.peopleUsers
                            size: 16
                            color: ClarityTokens.accent
                        }

                        Text {
                            Layout.fillWidth: true
                            text: modelData.isRoom
                                  ? ClarityStrings.composerEveryoneLabel
                                  : (modelData.displayName || modelData.insertLabel || "")
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            font.weight: modelData.isRoom ? Font.DemiBold : Font.Normal
                            elide: Text.ElideRight
                        }

                        Text {
                            visible: Boolean(modelData.isRoom)
                            text: "@everyone"
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }
                    }

                    MouseArea {
                        id: mItemArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.commitMention(modelData)
                    }
                }
            }
        }
    }

    // Caret-anchored `:shortcode:` emoji autocomplete backed by Rust `trailing_emoji_shortcode_query`
    ClarityFlyout {
        id: shortcodeFlyout
        objectName: "composerShortcodeFlyout"
        width: 280
        alignLeading: true
        preferredPlacement: 1

        property var matches: []
        property int selectedIndex: 0

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s2

            Repeater {
                model: shortcodeFlyout.matches

                Rectangle {
                    required property int index
                    required property var modelData
                    readonly property bool isHighlighted: index === shortcodeFlyout.selectedIndex || sItemArea.containsMouse

                    Layout.fillWidth: true
                    implicitHeight: 34
                    radius: ClarityTokens.radius_r6
                    color: isHighlighted ? ClarityTokens.surfaceSelected : "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s8
                        anchors.rightMargin: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s8

                        Text {
                            text: modelData.emoji || ""
                            font.family: "Noto Color Emoji"
                            font.pixelSize: 16
                        }

                        Text {
                            Layout.fillWidth: true
                            text: ":" + (modelData.shortcode || "") + ":"
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            elide: Text.ElideRight
                        }

                        Text {
                            text: modelData.name || ""
                            color: ClarityTokens.textTertiary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        id: sItemArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.commitShortcode(modelData)
                    }
                }
            }
        }
    }

    // Full 2,295-emoji Rust Catalog Emoji Picker Popover
    EmojiPickerPopover {
        id: emojiPicker
        objectName: "composerEmojiPicker"
        appController: root.appController
        onEmojiSelected: (emoji) => {
            if (!emoji) return
            const pos = composerField.cursorPosition
            const t = composerField.text
            composerField.text = t.slice(0, pos) + emoji + t.slice(pos)
            composerField.cursorPosition = pos + emoji.length
            composerField.forceActiveFocus()
        }
    }
}
