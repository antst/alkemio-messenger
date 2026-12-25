import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Clean Document Fallback Host (`docs/SPACES-UX-CONCEPT.md` §3.5):
// - ZERO developer jargon — uses canonical `ClarityStrings.officeFallbackUnavailable`.
// - ZERO duplicate `View only` badges (the single `View only` badge lives in the window header).
// - Keeps the attached Discussion drawer live beside it.
Rectangle {
    id: root
    objectName: "wopiFallbackHost"

    property var wopiController: null
    property string officeTypeLabel: ClarityStrings.officeTypeText
    property string officeTypeIcon: ClarityIcons.docOfficeText

    readonly property bool isLoading: Boolean(wopiController && wopiController.loading)
    readonly property bool hasWebUrl: Boolean(wopiController && wopiController.hasWebUrl)
    readonly property string titleText: (wopiController && wopiController.title) ? String(wopiController.title) : ClarityStrings.officeTypeText

    color: ClarityTokens.surfaceCanvas

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(480, parent.width - ClarityTokens.space_s32 * 2)
        implicitHeight: cardCol.implicitHeight + ClarityTokens.space_s24 * 2
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.surfaceRaised
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        ColumnLayout {
            id: cardCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: ClarityTokens.space_s24
            spacing: ClarityTokens.space_s16

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s12

                Rectangle {
                    Layout.preferredWidth: 44
                    Layout.preferredHeight: 44
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceSelected

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: root.officeTypeIcon
                        size: 22
                        color: ClarityTokens.accent
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    Text {
                        objectName: "wopiFallbackTitle"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: root.titleText
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        wrapMode: Text.Wrap
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: root.isLoading ? ClarityStrings.officeConnecting : root.officeTypeLabel
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                    }
                }
            }

            Text {
                objectName: "wopiFallbackMessage"
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: ClarityStrings.officeFallbackUnavailable
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
                lineHeight: 1.45
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    objectName: "wopiFallbackOpenBrowserBtn"
                    visible: root.hasWebUrl
                    variant: "primary"
                    implicitHeight: 36
                    iconSource: ClarityIcons.messageExternalLink
                    text: ClarityStrings.officeOpenInBrowser + " ↗"
                    onClicked: if (root.wopiController) root.wopiController.openInBrowser()
                }
            }
        }
    }
}
