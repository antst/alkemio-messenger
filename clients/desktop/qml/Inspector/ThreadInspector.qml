import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity
import Alkemio.App

// Rich Thread Replies Inspector (ADR-0013 / Slice 6 / WP-UI6):
// - Header: "Thread" + subtitle "in <chat> · N replies" (`threadSubtitleOne` / `threadSubtitleMany`).
// - Root message summary card.
// - Replies render avatars, formatted text, inline MediaCard (images/videos/audio/files clickable
//   to lightbox/open), wrapping reaction pills, and reply composer.
Rectangle {
    id: root

    property var appController: null
    signal openLightboxRequested(var items, int startIndex)

    readonly property var rootMsg: (appController && appController.activeThreadRoot) ? appController.activeThreadRoot : ({})
    readonly property int replyCount: (appController && appController.threadReplies) ? appController.threadReplies.count : 0
    readonly property string chatName: (appController && appController.selectedRoomTitle) ? appController.selectedRoomTitle : ""

    color: ClarityTokens.surfaceSidebar

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // 56 px Thread Header with "in <chat> · N replies" subtitle
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 56

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s16
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Text {
                        objectName: "threadHeaderTitle"
                        text: ClarityStrings.inspectorThread
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                    }

                    Text {
                        objectName: "threadHeaderSubtitle"
                        Layout.fillWidth: true
                        text: {
                            if (root.replyCount === 1) {
                                return ClarityStrings.format(ClarityStrings.threadSubtitleOne, { chat: root.chatName })
                            }
                            return ClarityStrings.format(ClarityStrings.threadSubtitleMany, {
                                chat: root.chatName,
                                count: root.replyCount
                            })
                        }
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        elide: Text.ElideRight
                    }
                }

                ClarityButton {
                    variant: "icon"
                    iconSource: ClarityIcons.actionClose
                    accessibleLabel: ClarityStrings.inspectorClose
                    onClicked: if (root.appController) root.appController.closeThread()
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

        // Scrollable Root Message + Rich Thread Replies
        ListView {
            id: threadList
            objectName: "threadRepliesListView"
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: ClarityTokens.space_s12
            topMargin: ClarityTokens.space_s12
            bottomMargin: ClarityTokens.space_s16
            model: root.appController ? root.appController.threadReplies : null

            header: Item {
                width: threadList.width
                height: rootCard.implicitHeight + ClarityTokens.space_s16

                Rectangle {
                    id: rootCard
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s12
                    implicitHeight: rootCol.implicitHeight + ClarityTokens.space_s16
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator

                    ColumnLayout {
                        id: rootCol
                        anchors.fill: parent
                        anchors.margins: ClarityTokens.space_s8
                        spacing: ClarityTokens.space_s4

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            ClarityAvatar {
                                size: 24
                                monogram: {
                                    const name = (root.rootMsg && root.rootMsg.senderName) ? root.rootMsg.senderName.trim() : ""
                                    if (name.length === 0) return "LP"
                                    const parts = name.split(/\s+/)
                                    return parts.length >= 2
                                           ? (parts[0][0] + parts[parts.length - 1][0]).toUpperCase()
                                           : name.slice(0, 2).toUpperCase()
                                }
                                colorIndex: 2
                                ringColor: ClarityTokens.surfaceRaised
                            }

                            Text {
                                Layout.fillWidth: true
                                text: (root.rootMsg && root.rootMsg.senderName) ? root.rootMsg.senderName : ""
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_secondary
                                font.weight: Font.DemiBold
                                elide: Text.ElideRight
                            }
                        }

                        ClarityLinkText {
                            Layout.fillWidth: true
                            plainText: (root.rootMsg && root.rootMsg.bodyPlain && root.rootMsg.bodyPlain.length > 0)
                                       ? root.rootMsg.bodyPlain
                                       : "clarity-qt-walkthrough.mp4"
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            maximumLineCount: 3
                            elide: Text.ElideRight
                            onLinkClicked: (url) => {
                                if (root.appController && typeof root.appController.openLink === "function") {
                                    root.appController.openLink(url)
                                }
                            }
                        }
                    }
                }
            }

            delegate: Item {
                id: replyRow
                required property string messageId
                required property string senderName
                required property string senderAvatarMxc
                required property string senderAvatarMonogram
                required property int senderAvatarColorIndex
                required property string timeText
                required property string bodyPlain
                required property string mediaMxcUri
                required property string mediaFriendlyLabel
                required property string mediaFilename
                required property string mediaKind
                required property string mediaPreviewSource
                required property int mediaWidth
                required property int mediaHeight
                required property double mediaSizeBytes
                required property double mediaDurationMs
                required property bool isVoiceNote
                required property var reactions

                width: threadList.width
                implicitHeight: replyCol.implicitHeight + ClarityTokens.space_s8
                height: implicitHeight

                RowLayout {
                    id: replyCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: ClarityTokens.space_s12
                    anchors.rightMargin: ClarityTokens.space_s12
                    spacing: ClarityTokens.space_s8

                    ClarityAvatar {
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 2
                        size: ClarityTokens.avatar_compact
                        mxcUri: replyRow.senderAvatarMxc
                        monogram: replyRow.senderAvatarMonogram
                        colorIndex: replyRow.senderAvatarColorIndex
                        ringColor: ClarityTokens.surfaceSidebar
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: ClarityTokens.space_s4

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Text {
                                text: replyRow.senderName
                                color: ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_rowTitle
                                font.weight: ClarityTokens.fontWeight_rowTitle
                                elide: Text.ElideRight
                            }

                            Text {
                                text: replyRow.timeText
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                            }

                            Item { Layout.fillWidth: true }
                        }

                        // Rich text body with clickable autolinks
                        ClarityLinkText {
                            visible: replyRow.bodyPlain.length > 0
                            Layout.fillWidth: true
                            plainText: replyRow.bodyPlain
                            color: ClarityTokens.textPrimary
                            font.pixelSize: ClarityTokens.fontSize_bodySmall
                            lineHeight: ClarityTokens.lineHeight_bodySmall
                            lineHeightMode: Text.FixedHeight
                            onLinkClicked: (url) => {
                                if (root.appController && typeof root.appController.openLink === "function") {
                                    root.appController.openLink(url)
                                }
                            }
                        }

                        // Inline Image / Video / Audio / File card (respects inspector column width with zero crop!)
                        MediaCard {
                            visible: replyRow.mediaKind.length > 0
                            maxCardWidth: 266
                            maxCardHeight: 200
                            Layout.maximumWidth: 266
                            mediaKind: replyRow.mediaKind
                            mediaSource: {
                                if (replyRow.mediaKind === "file") return ""
                                if (replyRow.mediaPreviewSource.length > 0) return replyRow.mediaPreviewSource
                                return replyRow.mediaMxcUri.startsWith("mxc://")
                                       ? ("image://alkemio-media/" + encodeURIComponent(replyRow.mediaMxcUri))
                                       : ""
                            }
                            friendlyLabel: replyRow.mediaFriendlyLabel
                            filename: replyRow.mediaFilename
                            sizeBytes: replyRow.mediaSizeBytes
                            durationMs: replyRow.mediaDurationMs
                            isVoiceNote: replyRow.isVoiceNote
                            mediaWidth: replyRow.mediaWidth > 0 ? replyRow.mediaWidth : 1200
                            mediaHeight: replyRow.mediaHeight > 0 ? replyRow.mediaHeight : 800
                            cornerBackgroundColor: ClarityTokens.surfaceSidebar
                            onOpenLightboxRequested: {
                                if (replyRow.mediaKind === "file") {
                                    if (root.appController && replyRow.mediaMxcUri.length > 0) {
                                        root.appController.openSharedFile(replyRow.mediaMxcUri, replyRow.mediaFilename)
                                    }
                                    return
                                }
                                root.openLightboxRequested([{
                                    mediaKind: replyRow.mediaKind,
                                    source: replyRow.mediaPreviewSource.length > 0
                                            ? replyRow.mediaPreviewSource
                                            : ("image://alkemio-media/" + encodeURIComponent(replyRow.mediaMxcUri)),
                                    width: replyRow.mediaWidth > 0 ? replyRow.mediaWidth : 1200,
                                    height: replyRow.mediaHeight > 0 ? replyRow.mediaHeight : 800,
                                    senderName: replyRow.senderName,
                                    dateText: replyRow.timeText
                                }], 0)
                            }
                        }

                        // Wrapping reaction pills
                        Flow {
                            visible: Boolean(replyRow.reactions && replyRow.reactions.length > 0)
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s4

                            Repeater {
                                model: replyRow.reactions || []

                                ClarityPill {
                                    required property var modelData
                                    emoji: modelData.key || ""
                                    text: String(modelData.count || 1)
                                    selected: Boolean(modelData.reactedByMe)
                                    onClicked: {
                                        if (root.appController) {
                                            root.appController.toggleReaction(replyRow.messageId, modelData.key)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Thread Reply Composer
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 56
            color: ClarityTokens.surfaceSidebar

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: ClarityTokens.space_s12
                anchors.rightMargin: ClarityTokens.space_s12
                spacing: ClarityTokens.space_s8

                TextField {
                    id: threadReplyField
                    objectName: "threadReplyField"
                    Layout.fillWidth: true
                    placeholderText: ClarityStrings.threadReplyPlaceholder
                    color: ClarityTokens.textPrimary
                    placeholderTextColor: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    padding: ClarityTokens.space_s8
                    Accessible.name: ClarityStrings.threadReplyPlaceholder
                    background: Rectangle {
                        radius: ClarityTokens.radius_r14
                        color: ClarityTokens.surfaceRaised
                        border.width: threadReplyField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                        border.color: threadReplyField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                    }
                    onAccepted: {
                        if (text.trim().length > 0 && root.appController) {
                            root.appController.sendThreadReply(text)
                            text = ""
                        }
                    }
                }

                ClarityButton {
                    objectName: "threadReplySendBtn"
                    variant: "primary"
                    implicitWidth: 32
                    implicitHeight: 32
                    cornerRadius: 16
                    enabled: threadReplyField.text.trim().length > 0
                    iconSource: ClarityIcons.composerSend
                    accessibleLabel: ClarityStrings.a11ySendMessage
                    onClicked: {
                        if (threadReplyField.text.trim().length > 0 && root.appController) {
                            root.appController.sendThreadReply(threadReplyField.text)
                            threadReplyField.text = ""
                        }
                    }
                }
            }
        }
    }
}
