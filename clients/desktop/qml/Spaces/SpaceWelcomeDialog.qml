import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// One-Time Welcome Dialog (`ADR-0018`):
// Shown ONLY on first visit when `welcomed_at_ms` is absent in `SpaceLensState`.
// Dismissing persists `welcomed_at_ms` via `set_space_lens_state_json` and drops straight into work.
Rectangle {
    id: root
    objectName: "spaceWelcomeDialog"

    property var appController: null
    readonly property var detail: (appController && appController.activeSpaceDetail) ? appController.activeSpaceDetail : ({})
    readonly property var summary: (detail && detail.summary) ? detail.summary : ({})
    readonly property string spaceName: summary.display_name ? String(summary.display_name) : ClarityStrings.spacesTitle
    readonly property string descriptionText: detail.description ? String(detail.description) : (summary.tagline ? String(summary.tagline) : "")
    readonly property string currentStageName: summary.current_stage_name ? String(summary.current_stage_name) : ""
    readonly property var leads: (detail && detail.leads) ? detail.leads : []
    readonly property var subspaces: (detail && detail.subspaces) ? detail.subspaces : []

    color: Qt.rgba(0, 0, 0, 0.45)

    MouseArea {
        anchors.fill: parent
        onClicked: if (root.appController) root.appController.dismissSpaceWelcome()
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(480, parent.width - ClarityTokens.space_s32 * 2)
        implicitHeight: dialogCol.implicitHeight + ClarityTokens.space_s24 * 2
        radius: ClarityTokens.radius_r14
        color: ClarityTokens.surfaceCanvas
        border.width: Clarity.hairline(Screen.devicePixelRatio)
        border.color: ClarityTokens.separator

        MouseArea {
            anchors.fill: parent
            // Absorb clicks inside the dialog card
        }

        ColumnLayout {
            id: dialogCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: ClarityTokens.space_s24
            spacing: ClarityTokens.space_s16

            RowLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s12

                ClarityAvatar {
                    size: 40
                    monogram: root.summary.avatar_monogram ? String(root.summary.avatar_monogram) : "S"
                    colorIndex: root.summary.avatar_color_index !== undefined ? root.summary.avatar_color_index : 1
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s2

                    Text {
                        objectName: "spaceWelcomeTitle"
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.format(ClarityStrings.spacesWelcomeTitle, { space: root.spaceName })
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        wrapMode: Text.Wrap
                    }

                    Text {
                        visible: root.currentStageName.length > 0
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        text: ClarityStrings.spacesCurrentStage + ": " + root.currentStageName
                        color: ClarityTokens.accent
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        font.weight: Font.Medium
                    }
                }
            }

            Text {
                visible: root.descriptionText.length > 0
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.descriptionText
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                wrapMode: Text.Wrap
                lineHeight: 1.45
            }

            RowLayout {
                visible: root.leads.length > 0
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Text {
                    textFormat: Text.PlainText
                    text: ClarityStrings.spacesLeads + ":"
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_caption
                    font.weight: Font.DemiBold
                }

                Repeater {
                    model: root.leads

                    Text {
                        required property var modelData
                        textFormat: Text.PlainText
                        text: modelData.display_name ? String(modelData.display_name) : ""
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_caption
                        font.weight: Font.Medium
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: ClarityTokens.space_s4

                Item { Layout.fillWidth: true }

                ClarityButton {
                    objectName: "spaceWelcomeContinueBtn"
                    variant: "primary"
                    implicitHeight: 36
                    text: ClarityStrings.spacesWelcomeContinue
                    onClicked: if (root.appController) root.appController.dismissSpaceWelcome()
                }
            }
        }
    }
}
