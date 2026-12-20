import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Zero-config Alkemio Clarity Sign-In screen backed 100% by generated ClarityTokens/Strings/Icons.
Item {
    id: root

    property var appController: null

    readonly property string authState: appController ? appController.authState : "signed_out"
    readonly property bool isCustomServer: appController ? appController.isCustomServer : false
    readonly property string serverHost: appController ? appController.serverHost : "alkem.io"

    Rectangle {
        anchors.fill: parent
        color: ClarityTokens.surfaceSidebar
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop {
                position: 0.0
                color: Qt.rgba(ClarityTokens.brandCyan.r, ClarityTokens.brandCyan.g, ClarityTokens.brandCyan.b,
                               ClarityTokens.dark ? 0.14 : 0.10)
            }
            GradientStop { position: 0.48; color: "transparent" }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }

    ClarityCard {
        id: signInCard
        anchors.centerIn: parent
        width: 380
        implicitHeight: cardColumn.implicitHeight + ClarityTokens.space_s32 * 2
        height: implicitHeight
        surfaceColor: ClarityTokens.surfaceCanvas
        cornerRadius: ClarityTokens.radius_r20
        elevation: 2

        ColumnLayout {
            id: cardColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: ClarityTokens.space_s32
            spacing: ClarityTokens.space_s16

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 84
                Layout.preferredHeight: 84
                radius: ClarityTokens.radius_r20
                color: "#FFFFFF"
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: ClarityTokens.separator

                Image {
                    anchors.centerIn: parent
                    width: 68
                    height: 68
                    source: "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"
                    sourceSize.width: 136
                    sourceSize.height: 136
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                Text {
                    objectName: "signInTitleText"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.authState === "restoring" ? ClarityStrings.signinRestoring : ClarityStrings.signinTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_display
                    font.weight: ClarityTokens.fontWeight_display
                    wrapMode: Text.WordWrap
                }

                Text {
                    visible: root.authState !== "restoring"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.authState === "waiting_in_browser"
                          ? ClarityStrings.signinWaiting
                          : ClarityStrings.signinSubtitle
                    color: ClarityTokens.textSecondary
                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                    lineHeight: ClarityTokens.lineHeight_bodySmall
                    lineHeightMode: Text.FixedHeight
                    wrapMode: Text.WordWrap
                }
            }

            ColumnLayout {
                visible: root.authState === "signed_out"
                Layout.fillWidth: true
                Layout.topMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s12

                ClarityButton {
                    objectName: "signInPrimaryButton"
                    Layout.fillWidth: true
                    variant: "primary"
                    text: ClarityStrings.signinPrimaryButton
                    onClicked: {
                        if (root.appController) root.appController.beginSignIn()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: ClarityStrings.signinBrowserHint
                    color: ClarityTokens.textTertiary
                    font.pixelSize: ClarityTokens.fontSize_secondary
                    wrapMode: Text.WordWrap
                }

                Rectangle {
                    objectName: "customServerChip"
                    visible: root.isCustomServer
                    Layout.alignment: Qt.AlignHCenter
                    radius: height / 2
                    color: ClarityTokens.surfaceSelected
                    implicitHeight: 26
                    implicitWidth: chipRow.implicitWidth + ClarityTokens.space_s16

                    Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: ClarityTokens.space_s8

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: ClarityStrings.format(ClarityStrings.signinServerChip, { host: root.serverHost })
                            color: ClarityTokens.accent
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            font.weight: Font.Medium
                        }

                        ClarityButton {
                            objectName: "resetServerChipButton"
                            variant: "icon"
                            implicitWidth: 18
                            implicitHeight: 18
                            iconSource: ClarityIcons.actionClose
                            accessibleLabel: ClarityStrings.signinServerDefaultLabel
                            onClicked: {
                                if (root.appController) root.appController.resetServerToDefault()
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                visible: root.authState === "waiting_in_browser"
                Layout.fillWidth: true
                Layout.topMargin: ClarityTokens.space_s8
                spacing: ClarityTokens.space_s8

                BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    running: root.authState === "waiting_in_browser"
                    implicitWidth: 28
                    implicitHeight: 28
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s8

                    ClarityButton {
                        Layout.fillWidth: true
                        variant: "secondary"
                        text: ClarityStrings.signinReopenBrowser
                        onClicked: {
                            if (root.appController) root.appController.reopenSignInBrowser()
                        }
                    }

                    ClarityButton {
                        objectName: "cancelSignInButton"
                        Layout.fillWidth: true
                        variant: "ghost"
                        text: ClarityStrings.signinCancel
                        onClicked: {
                            if (root.appController) root.appController.cancelSignIn()
                        }
                    }
                }
            }

            BusyIndicator {
                visible: root.authState === "restoring"
                running: root.authState === "restoring"
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 28
                implicitHeight: 28
            }
        }
    }

    ClarityButton {
        id: changeServerLink
        objectName: "changeServerLink"
        visible: root.authState === "signed_out"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: ClarityTokens.space_s24
        variant: "link"
        text: ClarityStrings.signinChangeServer
        onClicked: serverFlyout.openAnchoredTo(changeServerLink)
    }

    ClarityFlyout {
        id: serverFlyout
        objectName: "serverFlyout"
        width: 300
        preferredPlacement: 1

        property string validationError: ""

        ColumnLayout {
            width: parent.width
            spacing: ClarityTokens.space_s8

            ClarityButton {
                Layout.fillWidth: true
                variant: !root.isCustomServer ? "secondary" : "ghost"
                active: !root.isCustomServer
                text: ClarityStrings.signinServerDefaultLabel
                onClicked: {
                    serverFlyout.validationError = ""
                    if (root.appController) root.appController.resetServerToDefault()
                    serverFlyout.close()
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }

            Text {
                text: ClarityStrings.signinServerCustomLabel
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: ClarityTokens.fontWeight_caption
            }

            TextField {
                id: customServerField
                objectName: "customServerField"
                Layout.fillWidth: true
                placeholderText: ClarityStrings.signinServerPlaceholder
                text: root.isCustomServer && root.appController ? root.appController.serverUrl : ""
                color: ClarityTokens.textPrimary
                placeholderTextColor: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                padding: ClarityTokens.space_s8
                background: Rectangle {
                    radius: ClarityTokens.radius_r6
                    color: ClarityTokens.surfaceRaised
                    border.width: customServerField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                    border.color: customServerField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                }
                onAccepted: applyServerBtn.clicked()
            }

            Text {
                objectName: "serverValidationError"
                visible: serverFlyout.validationError.length > 0
                Layout.fillWidth: true
                text: serverFlyout.validationError
                color: ClarityTokens.danger
                font.pixelSize: ClarityTokens.fontSize_secondary
                wrapMode: Text.WordWrap
            }

            ClarityButton {
                id: applyServerBtn
                objectName: "applyCustomServerButton"
                Layout.fillWidth: true
                variant: "primary"
                implicitHeight: 34
                text: "Use Server"
                onClicked: {
                    if (!root.appController) return
                    const err = root.appController.setCustomServerUrl(customServerField.text)
                    serverFlyout.validationError = err
                    if (err.length === 0) {
                        serverFlyout.close()
                    }
                }
            }
        }
    }
}
