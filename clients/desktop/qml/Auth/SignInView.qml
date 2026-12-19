import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// Zero-config Alkemio Clarity Sign-In screen (Clarity §3.1 & WP-UI1 parity):
// - Single primary "Sign in to Alkemio" button (defaults to https://alkem.io)
// - Zero Matrix/OAuth/Homeserver jargon
// - Tucked-away "Change server…" flyout at the bottom + removable "Server: <host>" chip
// - Browser waiting state with "Reopen browser" and "Cancel"
Item {
    id: root

    property var appController: null

    readonly property string authState: appController ? appController.authState : "signed_out"
    readonly property bool isCustomServer: appController ? appController.isCustomServer : false
    readonly property string serverHost: appController ? appController.serverHost : "alkem.io"

    // Full-window sidebar surface with subtle brand-cyan gradient wash (Clarity §3.1)
    Rectangle {
        anchors.fill: parent
        color: Clarity.surfaceSidebar
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(9/255, 188/255, 212/255, Clarity.darkMode ? 0.14 : 0.10) }
            GradientStop { position: 0.48; color: "transparent" }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }

    // Centered 380 px card, radius 20
    ClarityCard {
        id: signInCard
        anchors.centerIn: parent
        width: 380
        implicitHeight: cardColumn.implicitHeight + Clarity.s32 * 2
        height: implicitHeight
        surfaceColor: Clarity.surfaceCanvas
        cornerRadius: Clarity.r20
        elevation: 2

        ColumnLayout {
            id: cardColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Clarity.s32
            spacing: Clarity.s16

            // Official Alkemio mark at 84 px inside a crisp rounded squircle container
            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 84
                Layout.preferredHeight: 84
                radius: Clarity.r20
                color: "#FFFFFF"
                border.width: Clarity.hairline(Screen.devicePixelRatio)
                border.color: Clarity.separator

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
                spacing: Clarity.s8

                Text {
                    objectName: "signInTitleText"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.authState === "restoring" ? Strings.signInRestoring : Strings.signInTitle
                    color: Clarity.textPrimary
                    font.pixelSize: Clarity.fontDisplaySize
                    font.weight: Font.DemiBold
                    wrapMode: Text.WordWrap
                }

                Text {
                    visible: root.authState !== "restoring"
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.authState === "waiting_in_browser"
                          ? Strings.signInWaiting
                          : Strings.signInSubtitle
                    color: Clarity.textSecondary
                    font.pixelSize: Clarity.fontBodySmallSize
                    lineHeight: 19
                    lineHeightMode: Text.FixedHeight
                    wrapMode: Text.WordWrap
                }
            }

            // Signed-out primary action
            ColumnLayout {
                visible: root.authState === "signed_out"
                Layout.fillWidth: true
                Layout.topMargin: Clarity.s8
                spacing: Clarity.s12

                ClarityButton {
                    objectName: "signInPrimaryButton"
                    Layout.fillWidth: true
                    variant: "primary"
                    text: Strings.signInPrimaryButton
                    onClicked: {
                        if (root.appController) root.appController.beginSignIn()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: Strings.signInBrowserHint
                    color: Clarity.textTertiary
                    font.pixelSize: Clarity.fontSecondarySize
                    wrapMode: Text.WordWrap
                }

                // Removable custom server chip shown ONLY when non-default server is active
                Rectangle {
                    objectName: "customServerChip"
                    visible: root.isCustomServer
                    Layout.alignment: Qt.AlignHCenter
                    radius: height / 2
                    color: Clarity.surfaceSelected
                    implicitHeight: 26
                    implicitWidth: chipRow.implicitWidth + Clarity.s16

                    Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: Clarity.s8

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: Strings.format(Strings.signInServerChip, { host: root.serverHost })
                            color: Clarity.accent
                            font.pixelSize: Clarity.fontSecondarySize
                            font.weight: Font.Medium
                        }

                        ClarityButton {
                            objectName: "resetServerChipButton"
                            variant: "icon"
                            implicitWidth: 18
                            implicitHeight: 18
                            iconName: "x"
                            accessibleLabel: Strings.signInServerDefaultLabel
                            onClicked: {
                                if (root.appController) root.appController.resetServerToDefault()
                            }
                        }
                    }
                }
            }

            // Browser waiting state
            ColumnLayout {
                visible: root.authState === "waiting_in_browser"
                Layout.fillWidth: true
                Layout.topMargin: Clarity.s8
                spacing: Clarity.s8

                BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    running: root.authState === "waiting_in_browser"
                    implicitWidth: 28
                    implicitHeight: 28
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Clarity.s8

                    ClarityButton {
                        Layout.fillWidth: true
                        variant: "secondary"
                        text: Strings.signInReopenBrowser
                        onClicked: {
                            if (root.appController) root.appController.reopenSignInBrowser()
                        }
                    }

                    ClarityButton {
                        objectName: "cancelSignInButton"
                        Layout.fillWidth: true
                        variant: "ghost"
                        text: Strings.signInCancel
                        onClicked: {
                            if (root.appController) root.appController.cancelSignIn()
                        }
                    }
                }
            }

            // Restoring session state
            BusyIndicator {
                visible: root.authState === "restoring"
                running: root.authState === "restoring"
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 28
                implicitHeight: 28
            }
        }
    }

    // Quiet bottom tertiary link: "Change server…"
    ClarityButton {
        id: changeServerLink
        objectName: "changeServerLink"
        visible: root.authState === "signed_out"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Clarity.s24
        variant: "link"
        text: Strings.signInChangeServer
        onClicked: serverFlyout.openAnchoredTo(changeServerLink)
    }

    ClarityFlyout {
        id: serverFlyout
        objectName: "serverFlyout"
        width: 300
        preferredPlacement: 1 // prefer above the bottom link

        property string validationError: ""

        ColumnLayout {
            width: parent.width
            spacing: Clarity.s8

            ClarityButton {
                Layout.fillWidth: true
                variant: !root.isCustomServer ? "secondary" : "ghost"
                active: !root.isCustomServer
                text: Strings.signInServerDefaultLabel
                onClicked: {
                    serverFlyout.validationError = ""
                    if (root.appController) root.appController.resetServerToDefault()
                    serverFlyout.close()
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: Clarity.hairline(Screen.devicePixelRatio)
                color: Clarity.separator
            }

            Text {
                text: Strings.signInServerCustomLabel
                color: Clarity.textSecondary
                font.pixelSize: Clarity.fontCaptionSize
                font.weight: Font.Medium
            }

            TextField {
                id: customServerField
                objectName: "customServerField"
                Layout.fillWidth: true
                placeholderText: Strings.signInServerPlaceholder
                text: root.isCustomServer && root.appController ? root.appController.serverUrl : ""
                color: Clarity.textPrimary
                placeholderTextColor: Clarity.textTertiary
                font.pixelSize: Clarity.fontBodySmallSize
                padding: Clarity.s8
                background: Rectangle {
                    radius: Clarity.r6
                    color: Clarity.surfaceRaised
                    border.width: customServerField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                    border.color: customServerField.activeFocus ? Clarity.accent : Clarity.separator
                }
                onAccepted: applyServerBtn.clicked()
            }

            Text {
                objectName: "serverValidationError"
                visible: serverFlyout.validationError.length > 0
                Layout.fillWidth: true
                text: serverFlyout.validationError
                color: Clarity.danger
                font.pixelSize: Clarity.fontSecondarySize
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
