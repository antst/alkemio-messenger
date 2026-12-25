import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Reusable Attached Discussion Drawer (`ADR-0018`):
// "A discussion never floats alone" — hosted in Space Workbench Col 3 AND inside
// Collabora WOPI / Whiteboard / Memo pop-out windows.
// - Explicit `textFormat: Text.PlainText` on ALL untrusted user/server text.
// - Pane-local `pendingSend` + `submittedText` composer ownership (never wipes draft on error).
// - Supports `/context` comment deep-link highlighting & auto-scroll (`highlightedMessageId`).
Rectangle {
    id: root
    objectName: "spaceDiscussionDrawer"

    property string drawerTitle: ClarityStrings.spacesDiscussion
    property var timelineModel: null
    property string highlightedMessageId: ""
    property string roomId: ""
    property string authState: "ready"
    property bool canCompose: true
    property var onSendMessage: null
    property var onCloseRequested: null
    property var signalOwner: null
    property bool acceptMainWorkbenchQuotes: false
    property bool watchVisible: false
    property bool isWatched: false
    property var onToggleWatch: null
    signal linkClicked(string url)

    // Parse leading `> ...` quote lines into structured PlainText quote + body (zero HTML injection!)
    function splitQuoteAndBody(raw) {
        if (!raw || raw.length === 0) return { quote: "", body: "" }
        const lines = raw.split(/\r?\n/)
        const quoteLines = []
        let idx = 0
        while (idx < lines.length && lines[idx].trim().startsWith(">")) {
            let stripped = lines[idx].trim().slice(1).trim()
            if (stripped.length >= 2 && stripped.startsWith("\"") && stripped.endsWith("\"")) {
                stripped = stripped.slice(1, -1)
            }
            if (stripped.length > 0) quoteLines.push(stripped)
            idx += 1
        }
        while (idx < lines.length && lines[idx].trim().length === 0) {
            idx += 1
        }
        return {
            quote: quoteLines.join("\n"),
            body: lines.slice(idx).join("\n")
        }
    }

    function applyQuotePrefill(prefillText) {
        if (!prefillText || prefillText.length === 0) return
        if (discussionInput.text.trim().length === 0) {
            discussionInput.text = prefillText
        } else {
            const cur = discussionInput.text
            const sep = cur.endsWith("\n\n") ? "" : (cur.endsWith("\n") ? "\n" : "\n\n")
            discussionInput.text = cur + sep + prefillText
        }
        discussionInput.forceActiveFocus()
        discussionInput.cursorPosition = discussionInput.text.length
    }

    property var draftsByRoomId: ({})
    property string activeDraftRoomId: ""

    Component.onCompleted: {
        activeDraftRoomId = roomId
    }

    function notifySendFinished(ok) {
        if (!composerRow.pendingSend) return
        const expected = composerRow.submittedText
        composerRow.pendingSend = false
        composerRow.submittedText = ""
        if (ok) {
            if (discussionInput.text === expected) {
                discussionInput.text = ""
            }
            if (activeDraftRoomId.length > 0 && draftsByRoomId[activeDraftRoomId] !== undefined) {
                const next = Object.assign({}, draftsByRoomId)
                delete next[activeDraftRoomId]
                draftsByRoomId = next
            }
            discussionListView.pinnedToBottom = true
            Qt.callLater(discussionListView.scrollToTargetOrBottom)
        }
    }

    // Isolate composer drafts strictly per roomId so switching Review responses or posts
    // NEVER leaks an unsent draft from Response 1 into Response 2 (`WP-M7-1e` R2 #5)!
    onRoomIdChanged: {
        composerRow.pendingSend = false
        composerRow.submittedText = ""
        const prevRoom = activeDraftRoomId
        if (prevRoom.length > 0 && prevRoom !== roomId) {
            const next = Object.assign({}, draftsByRoomId)
            if (discussionInput.text.length > 0) {
                next[prevRoom] = discussionInput.text
            } else {
                delete next[prevRoom]
            }
            draftsByRoomId = next
        }
        activeDraftRoomId = roomId
        const restored = (roomId.length > 0 && draftsByRoomId[roomId] !== undefined)
                         ? String(draftsByRoomId[roomId]) : ""
        if (discussionInput.text !== restored) {
            discussionInput.text = restored
        }
    }
    onAuthStateChanged: {
        composerRow.pendingSend = false
        composerRow.submittedText = ""
        if (authState !== "ready") {
            draftsByRoomId = ({})
            activeDraftRoomId = ""
            discussionInput.text = ""
        }
    }

    color: ClarityTokens.surfaceCanvas

    // Left hairline separator
    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Clarity.hairline(Screen.devicePixelRatio)
        color: ClarityTokens.separator
        z: 10
    }

    Connections {
        target: root.signalOwner
        ignoreUnknownSignals: true
        function onSpaceDiscussionSendFinished(ok) { root.notifySendFinished(ok) }
        function onDiscussionSendFinished(ok) { root.notifySendFinished(ok) }
        function onSpaceDiscussionQuoteRequested(prefill) {
            if (root.acceptMainWorkbenchQuotes) {
                root.applyQuotePrefill(prefill)
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 52 px Clarity Header
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: ClarityTokens.layout_headerHeight

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ClarityIcon {
                    iconUrl: ClarityIcons.spacesDiscussion
                    size: 16
                    color: ClarityTokens.accent
                }

                Text {
                    objectName: "spaceDiscussionTitleText"
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: root.drawerTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                    font.weight: ClarityTokens.fontWeight_rowTitle
                    elide: Text.ElideRight
                }

                ClarityButton {
                    objectName: "spaceDiscussionWatchBtn"
                    visible: root.watchVisible && root.roomId.length > 0
                    variant: "secondary"
                    active: root.isWatched
                    implicitHeight: 28
                    iconSource: ClarityIcons.navActivity
                    text: root.isWatched ? ClarityStrings.spacesRoomWatching : ClarityStrings.spacesRoomWatch
                    onClicked: if (typeof root.onToggleWatch === "function") root.onToggleWatch()
                }

                ClarityButton {
                    objectName: "spaceDiscussionCloseBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (typeof root.onCloseRequested === "function") root.onCloseRequested()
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

        // Virtualized Discussion Timeline
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: discussionListView
                objectName: "spaceDiscussionListView"
                anchors.fill: parent
                clip: true
                spacing: ClarityTokens.space_s8
                topMargin: ClarityTokens.space_s12
                bottomMargin: ClarityTokens.space_s12
                model: root.timelineModel
                boundsBehavior: Flickable.StopAtBounds

                property bool pinnedToBottom: true

                function scrollToTargetOrBottom() {
                    if (count <= 0) return
                    if (root.highlightedMessageId && root.highlightedMessageId.length > 0) {
                        for (let i = 0; i < count; ++i) {
                            const it = itemAtIndex(i)
                            if (it && it.messageId === root.highlightedMessageId) {
                                positionViewAtIndex(i, ListView.Center)
                                return
                            }
                        }
                    }
                    if (pinnedToBottom) {
                        positionViewAtEnd()
                    }
                }

                onCountChanged: Qt.callLater(scrollToTargetOrBottom)
                onContentHeightChanged: Qt.callLater(scrollToTargetOrBottom)
                onMovementEnded: pinnedToBottom = atYEnd
                onAtYEndChanged: if (atYEnd) pinnedToBottom = true
                Component.onCompleted: Qt.callLater(scrollToTargetOrBottom)

                Connections {
                    target: root
                    function onHighlightedMessageIdChanged() {
                        Qt.callLater(discussionListView.scrollToTargetOrBottom)
                    }
                }

                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                delegate: Item {
                    id: msgDelegate
                    required property string messageId
                    required property string senderName
                    required property string senderAvatarMxc
                    required property string senderAvatarMonogram
                    required property int senderAvatarColorIndex
                    required property bool isSelf
                    required property string timeText
                    required property string bodyPlain
                    required property string displayBodyPlain
                    required property string mediaFilename
                    required property string mediaFriendlyLabel

                    readonly property bool isHighlighted:
                        root.highlightedMessageId.length > 0 && messageId === root.highlightedMessageId
                    readonly property string shownBody:
                        displayBodyPlain.length > 0 ? displayBodyPlain : bodyPlain
                    readonly property var parsedQuote: root.splitQuoteAndBody(shownBody)

                    width: ListView.view ? ListView.view.width : 300
                    height: cardBox.implicitHeight

                    Rectangle {
                        id: cardBox
                        objectName: msgDelegate.isHighlighted ? "spaceDiscussionHighlightedRow" : "spaceDiscussionRow"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s12
                        radius: ClarityTokens.radius_r10
                        color: msgDelegate.isHighlighted
                               ? ClarityTokens.surfaceSelected
                               : (msgDelegate.isSelf ? ClarityTokens.surfaceOwn : ClarityTokens.surfaceRaised)
                        border.width: msgDelegate.isHighlighted ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                        border.color: msgDelegate.isHighlighted ? ClarityTokens.accent : ClarityTokens.separator
                        implicitHeight: rowLayout.implicitHeight + ClarityTokens.space_s16

                        RowLayout {
                            id: rowLayout
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            ClarityAvatar {
                                Layout.alignment: Qt.AlignTop
                                size: 28
                                mxcUri: msgDelegate.senderAvatarMxc
                                monogram: msgDelegate.senderAvatarMonogram
                                colorIndex: msgDelegate.senderAvatarColorIndex
                                ringColor: cardBox.color
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        objectName: "spaceDiscussionSenderText"
                                        Layout.fillWidth: true
                                        textFormat: Text.PlainText
                                        text: msgDelegate.senderName
                                        color: msgDelegate.isSelf ? ClarityTokens.accent : ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        textFormat: Text.PlainText
                                        text: msgDelegate.timeText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                // Styled Clarity left-accented Quote Block (100% Text.PlainText, zero raw `>`)
                                Rectangle {
                                    objectName: "spaceDiscussionQuoteCard"
                                    visible: msgDelegate.parsedQuote.quote.length > 0
                                    Layout.fillWidth: true
                                    implicitHeight: quoteTxt.implicitHeight + ClarityTokens.space_s12
                                    radius: ClarityTokens.radius_r6
                                    color: msgDelegate.isSelf ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceCanvas
                                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                                    border.color: ClarityTokens.separator
                                    clip: true

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        width: 3
                                        color: ClarityTokens.accent
                                    }

                                    Text {
                                        id: quoteTxt
                                        objectName: "spaceDiscussionQuoteText"
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: ClarityTokens.space_s12
                                        anchors.rightMargin: ClarityTokens.space_s8
                                        textFormat: Text.PlainText
                                        text: msgDelegate.parsedQuote.quote
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                        font.italic: true
                                        wrapMode: Text.Wrap
                                        lineHeight: 1.35
                                    }
                                }

                                ClarityLinkText {
                                    objectName: "spaceDiscussionBodyText"
                                    visible: msgDelegate.parsedQuote.body.length > 0
                                    Layout.fillWidth: true
                                    plainText: msgDelegate.parsedQuote.body
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    lineHeight: 1.35
                                    onLinkClicked: (url) => root.linkClicked(url)
                                }

                                Text {
                                    visible: msgDelegate.shownBody.length === 0 &&
                                             (msgDelegate.mediaFilename.length > 0 || msgDelegate.mediaFriendlyLabel.length > 0)
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: msgDelegate.mediaFilename.length > 0
                                          ? ("📎 " + msgDelegate.mediaFilename)
                                          : msgDelegate.mediaFriendlyLabel
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                    font.italic: true
                                    wrapMode: Text.Wrap
                                }
                            }
                        }
                    }
                }
            }

            // Empty state
            Text {
                visible: discussionListView.count === 0
                anchors.centerIn: parent
                width: Math.min(220, parent.width - ClarityTokens.space_s32)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: ClarityStrings.spacesEmptyList
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_secondary
            }
        }

        // Bottom Composer (pane-local pendingSend ownership)
        Rectangle {
            visible: root.canCompose
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(132, Math.max(60, composerRow.implicitHeight + ClarityTokens.space_s24))
            color: ClarityTokens.surfaceCanvas

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            RowLayout {
                id: composerRow
                objectName: "spaceDiscussionComposerRow"
                property bool pendingSend: false
                property string submittedText: ""
                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                function submitMessage() {
                    const trimmed = discussionInput.text.trim()
                    if (trimmed.length === 0 || pendingSend || typeof root.onSendMessage !== "function") return
                    submittedText = discussionInput.text
                    pendingSend = true
                    root.onSendMessage(trimmed)
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.minimumHeight: 36
                    Layout.preferredHeight: Math.min(96, Math.max(36, discussionInput.contentHeight + ClarityTokens.space_s16))
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: discussionInput.activeFocus ? 1.5 : 0
                    border.color: ClarityTokens.accent

                    ScrollView {
                        anchors.fill: parent
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s12
                        clip: true

                        TextArea {
                            id: discussionInput
                            objectName: "spaceDiscussionInput"
                            placeholderText: ClarityStrings.spacesWriteCommentPlaceholder
                            color: ClarityTokens.textPrimary
                            placeholderTextColor: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            wrapMode: TextArea.Wrap
                            background: null
                            topPadding: 8
                            bottomPadding: 8
                            leftPadding: 0
                            rightPadding: 0
                            Keys.onPressed: (event) => {
                                if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) &&
                                    !(event.modifiers & Qt.ShiftModifier)) {
                                    composerRow.submitMessage()
                                    event.accepted = true
                                }
                            }

                            ClaritySpellCheck {
                                objectName: "spaceDiscussionSpellCheck"
                                target: discussionInput
                            }
                        }
                    }
                }

                ClarityButton {
                    objectName: "spaceDiscussionSendBtn"
                    Layout.alignment: Qt.AlignBottom
                    variant: "primary"
                    implicitWidth: 36
                    implicitHeight: 36
                    cornerRadius: 18
                    enabled: !composerRow.pendingSend && discussionInput.text.trim().length > 0
                    iconSource: ClarityIcons.composerSend
                    accessibleLabel: ClarityStrings.a11ySendMessage
                    onClicked: composerRow.submitMessage()
                }
            }
        }
    }
}
