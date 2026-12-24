import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Guarded Document Preview Host when `Qt6WebEngineQuick` is not bundled in this Qt build:
// Displays calm, jargon-free user copy (zero "WOPI" technical strings!), document title & type,
// `View only` status when applicable, `Open in browser` (strictly canonical `webUrl`), and `Reload`,
// while keeping the attached Discussion drawer 100% live beside it.
Rectangle {
    id: root
    objectName: "wopiFallbackHost"

    property var wopiController: null
    property string officeTypeLabel: ClarityStrings.officeTypeText
    property string officeTypeIcon: ClarityIcons.docOfficeText

    readonly property bool isLoading: Boolean(wopiController && wopiController.loading)
    readonly property bool hasError: Boolean(wopiController && wopiController.errorText && String(wopiController.errorText).length > 0)
    readonly property bool hasLoadedSession: Boolean(wopiController && wopiController.editorUrl && String(wopiController.editorUrl).length > 0)
    readonly property bool isViewOnly: Boolean(wopiController && hasLoadedSession && !hasError && !wopiController.canEdit && !isLoading)
    readonly property bool hasWebUrl: Boolean(wopiController && wopiController.hasWebUrl)
    readonly property string verifiedHost: (wopiController && wopiController.verifiedHost) ? String(wopiController.verifiedHost) : ""
    readonly property string titleText: (wopiController && wopiController.title) ? String(wopiController.title) : ClarityStrings.officeTypeText
    readonly property string deniedReason: (wopiController && wopiController.editDeniedReason) ? String(wopiController.editDeniedReason) : ""

    color: ClarityTokens.surfaceCanvas

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(520, parent.width - ClarityTokens.space_s32 * 2)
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
                    Layout.preferredWidth: 48
                    Layout.preferredHeight: 48
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceSelected

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: root.officeTypeIcon
                        size: 24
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

                    RowLayout {
                        spacing: ClarityTokens.space_s8

                        Text {
                            textFormat: Text.PlainText
                            text: root.officeTypeLabel
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                        }

                        Rectangle {
                            visible: root.isLoading || root.isViewOnly
                            radius: ClarityTokens.radius_capsule
                            color: ClarityTokens.surfaceCanvas
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: root.isViewOnly ? ClarityTokens.warning : ClarityTokens.separator
                            implicitHeight: 20
                            implicitWidth: modeTxt.implicitWidth + ClarityTokens.space_s12

                            Text {
                                id: modeTxt
                                objectName: "wopiFallbackAccessBadge"
                                anchors.centerIn: parent
                                textFormat: Text.PlainText
                                text: root.isLoading ? ClarityStrings.officeConnecting : ClarityStrings.officeViewOnly
                                color: root.isViewOnly ? ClarityTokens.warning : ClarityTokens.textSecondary
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                            }
                        }
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: qsTr("The embedded document viewer isn't included in this build. Open this document in your browser while keeping Discussion live beside it.")
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
                lineHeight: 1.45
            }

            Text {
                visible: root.isViewOnly && root.deniedReason.length > 0
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.deniedReason
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                wrapMode: Text.Wrap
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
                    text: ClarityStrings.officeOpenInBrowser
                    onClicked: if (root.wopiController) root.wopiController.openInBrowser()
                }

                ClarityButton {
                    objectName: "wopiFallbackReloadBtn"
                    variant: "secondary"
                    implicitHeight: 36
                    iconSource: ClarityIcons.statusRefresh
                    text: ClarityStrings.officeReload
                    onClicked: if (root.wopiController) root.wopiController.reloadSession()
                }
            }
        }
    }
}
