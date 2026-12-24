import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Guarded Collabora Office (`WOPI`) Fallback Host when `Qt6WebEngineQuick` is not installed
// in the Qt prefix (e.g. headless offscreen CI / lightweight desktop build):
// Displays verified document metadata, View-Only / Editable badge, verified Collabora host,
// `Open in browser`, and `Reload`, while the attached Discussion drawer stays 100% live!
Rectangle {
    id: root
    objectName: "wopiFallbackHost"

    property var wopiController: null
    property string officeTypeLabel: ClarityStrings.officeTypeText
    property string officeTypeIcon: ClarityIcons.docOfficeText

    readonly property bool isLoading: Boolean(wopiController && wopiController.loading)
    readonly property bool canEdit: Boolean(wopiController && wopiController.canEdit)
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
                            radius: ClarityTokens.radius_capsule
                            color: root.canEdit ? ClarityTokens.surfaceSelected : ClarityTokens.surfaceCanvas
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: root.canEdit ? ClarityTokens.accent : ClarityTokens.warning
                            implicitHeight: 20
                            implicitWidth: modeTxt.implicitWidth + ClarityTokens.space_s12

                            Text {
                                id: modeTxt
                                objectName: "wopiFallbackAccessBadge"
                                anchors.centerIn: parent
                                textFormat: Text.PlainText
                                text: root.isLoading ? ClarityStrings.officeConnecting
                                      : (root.canEdit ? "Editable" : ClarityStrings.officeViewOnly)
                                color: root.canEdit ? ClarityTokens.accent : ClarityTokens.warning
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                            }
                        }
                    }
                }
            }

            Rectangle {
                visible: root.verifiedHost.length > 0
                Layout.fillWidth: true
                implicitHeight: hostInfoRow.implicitHeight + ClarityTokens.space_s16
                radius: ClarityTokens.radius_r6
                color: ClarityTokens.surfaceCanvas
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator

                RowLayout {
                    id: hostInfoRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: ClarityTokens.space_s8
                    spacing: ClarityTokens.space_s8

                    ClarityIcon {
                        iconUrl: ClarityIcons.statusLock
                        size: 14
                        color: ClarityTokens.success
                    }

                    Text {
                        objectName: "wopiFallbackVerifiedHost"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: "Verified Collabora WOPI host: " + root.verifiedHost
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        elide: Text.ElideRight
                    }
                }
            }

            Text {
                visible: !root.canEdit && root.deniedReason.length > 0
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.deniedReason
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ClarityButton {
                    objectName: "wopiFallbackOpenBrowserBtn"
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
