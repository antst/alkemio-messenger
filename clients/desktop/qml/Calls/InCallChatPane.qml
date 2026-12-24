import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Dedicated In-Call Chat Pane bound strictly to `appController.callTimeline` (`callRoomId`),
// independent of the main window's `selectedRoomId`. Hosted as Col 3 (Docked) in MessengerShell
// or Col 2 (Undocked) in CallWindow.
Rectangle {
    id: root

    property var appController: null
    property bool isUndocked: false

    function escapeHtml(raw) {
        return raw.replace(/&/g, "&amp;")
                  .replace(/</g, "&lt;")
                  .replace(/>/g, "&gt;")
                  .replace(/"/g, "&quot;")
    }

    function formatInlineRichText(raw) {
        let s = escapeHtml(raw)
        // Inline code spans `code`
        const codeBg = ClarityTokens.dark ? "#2A2F36" : "#E8EDF2"
        s = s.replace(/`([^`\n]+)`/g, function(_, code) {
            return "<span style=\"font-family:monospace;background-color:" + codeBg + ";\">&nbsp;" + code + "&nbsp;</span>"
        })
        // Bold **text**
        s = s.replace(/\*\*([^*\n]+)\*\*/g, "<b>$1</b>")
        // Italic *text*
        s = s.replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<i>$2</i>")
        // Clickable https:// / http:// links
        const linkColor = ClarityTokens.accent.toString()
        s = s.replace(/(https?:\/\/[^\s<]+)/g, function(url) {
            return "<a href=\"" + url + "\" style=\"color:" + linkColor + ";text-decoration:underline;\">" + url + "</a>"
        })
        return s.replace(/\r?\n/g, "<br/>")
    }

    function parseBodyBlocks(shown) {
        if (!shown || shown.length === 0) return []
        const blocks = []
        const fenceRe = /```[^\n]*\n([\s\S]*?)```/g
        let lastIdx = 0
        let m
        while ((m = fenceRe.exec(shown)) !== null) {
            const before = shown.slice(lastIdx, m.index).trim()
            if (before.length > 0) {
                const paras = before.split(/\r?\n[ \t]*\r?\n/)
                for (let i = 0; i < paras.length; ++i) {
                    const p = paras[i].trim()
                    if (p.length > 0) blocks.push({ kind: "text", text: p })
                }
            }
            const codeText = (m[1] || "").replace(/\r?\n$/, "")
            if (codeText.length > 0) {
                blocks.push({ kind: "code", text: codeText })
            }
            lastIdx = fenceRe.lastIndex
        }
        const tail = shown.slice(lastIdx).trim()
        if (tail.length > 0) {
            const paras = tail.split(/\r?\n[ \t]*\r?\n/)
            for (let i = 0; i < paras.length; ++i) {
                const p = paras[i].trim()
                if (p.length > 0) blocks.push({ kind: "text", text: p })
            }
        }
        return blocks
    }

    color: ClarityTokens.surfaceCanvas

    // Left hairline divider separating CallStage from In-Call Chat
    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Clarity.hairline(Screen.devicePixelRatio)
        color: ClarityTokens.separator
        z: 10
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
                    iconUrl: ClarityIcons.callChat
                    size: 16
                    color: ClarityTokens.accent
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    Text {
                        Layout.fillWidth: true
                        text: ClarityStrings.callsChat
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                        font.weight: ClarityTokens.fontWeight_rowTitle
                        elide: Text.ElideRight
                    }

                    Text {
                        objectName: "inCallChatRoomTitle"
                        visible: text.length > 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: (root.appController && root.appController.callRoomTitle)
                              ? root.appController.callRoomTitle : ""
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        elide: Text.ElideRight
                    }
                }

                ClarityButton {
                    objectName: "inCallChatCloseBtn"
                    variant: "icon"
                    implicitWidth: 28
                    implicitHeight: 28
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.callsHideChat
                    onClicked: if (root.appController) root.appController.setCallChatVisible(false)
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

        // Virtualized Call-Room Timeline
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: callChatListView
                objectName: "inCallChatListView"
                anchors.fill: parent
                clip: true
                spacing: ClarityTokens.space_s4
                topMargin: ClarityTokens.space_s12
                bottomMargin: ClarityTokens.space_s12
                model: root.appController ? root.appController.callTimeline : null

                property bool pinnedToBottom: true

                function pinIfSticky() {
                    if (pinnedToBottom && count > 0) {
                        positionViewAtEnd()
                    }
                }

                onCountChanged: Qt.callLater(pinIfSticky)
                onContentHeightChanged: Qt.callLater(pinIfSticky)
                onMovementEnded: pinnedToBottom = atYEnd
                onAtYEndChanged: if (atYEnd) pinnedToBottom = true
                Component.onCompleted: Qt.callLater(pinIfSticky)

                Connections {
                    target: callChatListView.model
                    function onModelReset() {
                        Qt.callLater(callChatListView.pinIfSticky)
                    }
                }

                ScrollBar.vertical: ScrollBar {
                    policy: ScrollBar.AsNeeded
                }

                delegate: Item {
                    id: callMsgDelegate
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
                    required property bool isGroupStart

                    readonly property string primaryText: displayBodyPlain.length > 0 ? displayBodyPlain : bodyPlain
                    readonly property var bodyBlocks: root.parseBodyBlocks(primaryText)
                    readonly property bool isAttachmentOnly: bodyBlocks.length === 0 &&
                        (mediaFilename.length > 0 || mediaFriendlyLabel.length > 0)

                    width: ListView.view ? ListView.view.width : 300
                    height: msgBox.implicitHeight + ClarityTokens.space_s4

                    Rectangle {
                        id: msgBox
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: ClarityTokens.space_s12
                        anchors.rightMargin: ClarityTokens.space_s12
                        radius: ClarityTokens.radius_r10
                        color: callMsgDelegate.isSelf ? ClarityTokens.surfaceOwn : "transparent"
                        implicitHeight: msgCol.implicitHeight + ClarityTokens.space_s16

                        RowLayout {
                            id: msgCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: ClarityTokens.space_s8
                            spacing: ClarityTokens.space_s8

                            Item {
                                Layout.preferredWidth: 28
                                Layout.preferredHeight: 28
                                Layout.alignment: Qt.AlignTop

                                ClarityAvatar {
                                    visible: callMsgDelegate.isGroupStart
                                    anchors.fill: parent
                                    size: 28
                                    mxcUri: callMsgDelegate.senderAvatarMxc
                                    monogram: callMsgDelegate.senderAvatarMonogram
                                    colorIndex: callMsgDelegate.senderAvatarColorIndex
                                    ringColor: callMsgDelegate.isSelf ? ClarityTokens.surfaceOwn : ClarityTokens.surfaceCanvas
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                RowLayout {
                                    visible: callMsgDelegate.isGroupStart
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        objectName: "inCallChatSenderName"
                                        textFormat: Text.PlainText
                                        text: callMsgDelegate.senderName
                                        color: callMsgDelegate.isSelf ? ClarityTokens.accent : ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        text: callMsgDelegate.timeText
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_caption
                                    }
                                }

                                // Rich-text paragraphs & styled code blocks (identical to main timeline, zero raw fences)
                                ColumnLayout {
                                    visible: callMsgDelegate.bodyBlocks.length > 0
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s4

                                    Repeater {
                                        model: callMsgDelegate.bodyBlocks

                                        Item {
                                            required property var modelData
                                            readonly property bool isCode: modelData.kind === "code"
                                            Layout.fillWidth: true
                                            implicitHeight: isCode ? codeCard.implicitHeight : richPara.implicitHeight

                                            Text {
                                                id: richPara
                                                visible: !parent.isCode
                                                width: parent.width
                                                textFormat: Text.RichText
                                                text: parent.isCode ? "" : root.formatInlineRichText(parent.modelData.text)
                                                color: ClarityTokens.textPrimary
                                                linkColor: ClarityTokens.accent
                                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                                wrapMode: Text.Wrap
                                                onLinkActivated: (link) => {
                                                    if (root.appController && typeof root.appController.openLink === "function") {
                                                        root.appController.openLink(link)
                                                    } else if (root.appController && typeof root.appController.openExternalUrl === "function") {
                                                        root.appController.openExternalUrl(link)
                                                    }
                                                }
                                            }

                                            Rectangle {
                                                id: codeCard
                                                objectName: "inCallChatCodeBlock"
                                                visible: parent.isCode
                                                width: parent.width
                                                implicitHeight: codeTxt.implicitHeight + ClarityTokens.space_s12
                                                radius: ClarityTokens.radius_r6
                                                color: callMsgDelegate.isSelf ? ClarityTokens.surfaceCanvas : ClarityTokens.surfaceRaised
                                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                                border.color: ClarityTokens.separator

                                                Text {
                                                    id: codeTxt
                                                    objectName: "inCallChatCodeText"
                                                    anchors.left: parent.left
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    anchors.leftMargin: ClarityTokens.space_s8
                                                    anchors.rightMargin: ClarityTokens.space_s8
                                                    textFormat: Text.PlainText
                                                    text: parent.parent.isCode ? parent.parent.modelData.text : ""
                                                    color: ClarityTokens.textPrimary
                                                    font.family: Qt.platform.os === "windows" ? "Consolas" : "monospace"
                                                    font.pixelSize: ClarityTokens.fontSize_mono
                                                    wrapMode: Text.WrapAnywhere
                                                }
                                            }
                                        }
                                    }
                                }

                                // Attachment fallback when a message carries only media/file
                                Text {
                                    objectName: "inCallChatAttachmentText"
                                    visible: callMsgDelegate.isAttachmentOnly
                                    Layout.fillWidth: true
                                    textFormat: Text.PlainText
                                    text: callMsgDelegate.mediaFilename.length > 0
                                          ? ("📎 " + callMsgDelegate.mediaFilename)
                                          : callMsgDelegate.mediaFriendlyLabel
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

            // Calm empty state when the call room has no messages yet
            Text {
                visible: callChatListView.count === 0
                anchors.centerIn: parent
                width: Math.min(220, parent.width - ClarityTokens.space_s32)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: ClarityStrings.format(ClarityStrings.composerPlaceholderChat, {
                    name: (root.appController && root.appController.callRoomTitle) ? root.appController.callRoomTitle : ClarityStrings.callsChat
                })
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_secondary
            }
        }

        // Bottom Call-Room Composer (Opus D7 + R3: pane-local send ownership & stale-session unlock)
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(120, Math.max(56, composerRow.implicitHeight + ClarityTokens.space_s16))
            color: ClarityTokens.surfaceCanvas

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            Connections {
                target: root.appController
                ignoreUnknownSignals: true
                function onCallChatSendFinished(ok) {
                    if (!composerRow.pendingSend) return
                    const expectedText = composerRow.submittedText
                    composerRow.pendingSend = false
                    composerRow.submittedText = ""
                    if (ok) {
                        if (callChatInput.text === expectedText) {
                            callChatInput.text = ""
                        }
                        callChatListView.pinnedToBottom = true
                        Qt.callLater(callChatListView.pinIfSticky)
                    }
                }
            }

            RowLayout {
                id: composerRow
                objectName: "inCallChatComposerRow"
                property bool pendingSend: false
                property string submittedText: ""
                readonly property string boundCallRoomId: (root.appController && root.appController.callRoomId)
                                                          ? String(root.appController.callRoomId) : ""
                readonly property string boundAuthState: (root.appController && root.appController.authState)
                                                         ? String(root.appController.authState) : ""

                onBoundCallRoomIdChanged: {
                    pendingSend = false
                    submittedText = ""
                }
                onBoundAuthStateChanged: {
                    pendingSend = false
                    submittedText = ""
                }

                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                function submitMessage() {
                    const trimmed = callChatInput.text.trim()
                    if (trimmed.length === 0 || !root.appController || pendingSend) return
                    submittedText = callChatInput.text
                    pendingSend = true
                    root.appController.sendCallChatMessage(trimmed)
                }

                TextField {
                    id: callChatInput
                    objectName: "inCallChatInput"
                    Layout.fillWidth: true
                    Layout.preferredHeight: 36
                    placeholderText: ClarityStrings.format(ClarityStrings.composerPlaceholderChat, {
                        name: (root.appController && root.appController.callRoomTitle) ? root.appController.callRoomTitle : ClarityStrings.callsChat
                    })
                    color: ClarityTokens.textPrimary
                    placeholderTextColor: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    leftPadding: ClarityTokens.space_s12
                    rightPadding: ClarityTokens.space_s12
                    onAccepted: composerRow.submitMessage()

                    background: Rectangle {
                        radius: ClarityTokens.radius_r10
                        color: ClarityTokens.surfaceRaised
                        border.width: callChatInput.activeFocus ? 1.5 : 0
                        border.color: ClarityTokens.accent
                    }
                }

                ClarityButton {
                    objectName: "inCallChatSendBtn"
                    variant: "primary"
                    implicitWidth: 36
                    implicitHeight: 36
                    cornerRadius: 18
                    enabled: !composerRow.pendingSend && callChatInput.text.trim().length > 0
                    iconSource: ClarityIcons.composerSend
                    accessibleLabel: ClarityStrings.a11ySendMessage
                    onClicked: composerRow.submitMessage()
                }
            }
        }
    }
}
