import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import Alkemio.Clarity

// In-window Own Profile Editor + 80 px Circular Avatar Upload/Remove Dialog (Slice 5 / WP-UI5).
ClarityDialog {
    id: root

    property var appController: null
    readonly property var myProfile: appController ? appController.myProfile : ({})
    readonly property bool hasAvatar: Boolean(myProfile && myProfile.avatarMxcUri && myProfile.avatarMxcUri.length > 0)
    readonly property bool isUploading: Boolean(appController && appController.myAvatarUploading)
    readonly property bool isSaving: Boolean(appController && appController.myProfileSaving)

    width: 480
    title: ClarityStrings.profileEdit.replace("…", "")

    function openProfileEditor() {
        if (appController && (!myProfile || Object.keys(myProfile).length === 0)) {
            appController.refreshMyProfile()
        }
        syncFieldsFromProfile()
        open()
        displayNameField.forceActiveFocus()
    }

    function syncFieldsFromProfile() {
        const p = root.myProfile || {}
        displayNameField.text = p.displayName || ""
        taglineField.text = p.tagline || ""
        bioField.text = p.description || ""
    }

    Connections {
        target: root.appController
        function onMyProfileChanged() {
            if (root.visible && !displayNameField.activeFocus && !taglineField.activeFocus && !bioField.activeFocus) {
                if (displayNameField.text.length === 0) {
                    root.syncFieldsFromProfile()
                }
            }
        }
    }

    ColumnLayout {
        width: parent.width
        spacing: ClarityTokens.space_s16

        // Avatar Hero Row (80 px circular avatar + Choose Photo… / Remove Photo)
        RowLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s16

            Item {
                Layout.preferredWidth: 80
                Layout.preferredHeight: 80

                ClarityAvatar {
                    id: editorAvatar
                    objectName: "profileEditorAvatar"
                    anchors.fill: parent
                    size: 80
                    mxcUri: (root.myProfile && root.myProfile.avatarMxcUri) ? root.myProfile.avatarMxcUri : ""
                    monogram: (root.myProfile && root.myProfile.avatarMonogram) ? root.myProfile.avatarMonogram : "AM"
                    colorIndex: (root.myProfile && root.myProfile.avatarColorIndex !== undefined) ? root.myProfile.avatarColorIndex : 0
                    ringColor: ClarityTokens.surfaceOverlay
                }

                // Subtle hairline ring so light-background photos keep a crisp circular edge
                Rectangle {
                    anchors.fill: parent
                    radius: width / 2
                    color: "transparent"
                    border.width: Clarity.hairline(Screen.devicePixelRatio)
                    border.color: ClarityTokens.separator
                }

                // Uploading dim scrim
                Rectangle {
                    visible: root.isUploading
                    anchors.fill: parent
                    radius: width / 2
                    color: Qt.rgba(0, 0, 0, 0.45)

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: ClarityIcons.statusRefresh
                        size: 20
                        color: "#FFFFFF"
                    }
                }

                // Subtle camera action badge on bottom-right corner
                Rectangle {
                    visible: !root.isUploading
                    width: 26
                    height: 26
                    radius: 13
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    color: ClarityTokens.accent
                    border.width: 2
                    border.color: ClarityTokens.surfaceOverlay

                    ClarityIcon {
                        anchors.centerIn: parent
                        iconUrl: ClarityIcons.peopleCamera
                        size: 13
                        color: ClarityTokens.textOnAccent
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.appController) root.appController.pickAndUploadMyAvatar()
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: ClarityTokens.space_s8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: ClarityTokens.space_s2

                    Text {
                        Layout.fillWidth: true
                        text: (root.myProfile && root.myProfile.displayName) ? root.myProfile.displayName : ""
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: text.length > 0
                        Layout.fillWidth: true
                        text: (root.myProfile && root.myProfile.handle) ? ("@" + root.myProfile.handle) : ""
                        color: ClarityTokens.textSecondary
                        font.pixelSize: ClarityTokens.fontSize_secondary
                        elide: Text.ElideRight
                    }
                }

                RowLayout {
                    spacing: ClarityTokens.space_s8

                    ClarityButton {
                        objectName: "choosePhotoButton"
                        variant: "secondary"
                        implicitHeight: 32
                        enabled: !root.isUploading
                        iconSource: ClarityIcons.peopleCamera
                        text: root.isUploading ? ClarityStrings.profileUploadingPhoto : ClarityStrings.profileChoosePhoto
                        onClicked: if (root.appController) root.appController.pickAndUploadMyAvatar()
                    }

                    ClarityButton {
                        objectName: "removePhotoButton"
                        variant: "ghost"
                        destructive: true
                        implicitHeight: 32
                        visible: root.hasAvatar
                        enabled: !root.isUploading
                        text: ClarityStrings.profileRemovePhoto
                        onClicked: if (root.appController) root.appController.removeMyAvatar()
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: Clarity.hairline(Screen.devicePixelRatio)
            color: ClarityTokens.separator
        }

        // Display Name
        ColumnLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s4

            Text {
                text: "Display name"
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: ClarityTokens.fontWeight_caption
            }

            TextField {
                id: displayNameField
                objectName: "profileDisplayNameField"
                Layout.fillWidth: true
                placeholderText: "Your name"
                color: ClarityTokens.textPrimary
                placeholderTextColor: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                padding: ClarityTokens.space_s8
                background: Rectangle {
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: displayNameField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                    border.color: displayNameField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                }
            }
        }

        // Tagline
        ColumnLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s4

            Text {
                text: "Tagline"
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: ClarityTokens.fontWeight_caption
            }

            TextField {
                id: taglineField
                objectName: "profileTaglineField"
                Layout.fillWidth: true
                placeholderText: "Role or short headline"
                color: ClarityTokens.textPrimary
                placeholderTextColor: ClarityTokens.textTertiary
                font.pixelSize: ClarityTokens.fontSize_bodySmall
                padding: ClarityTokens.space_s8
                background: Rectangle {
                    radius: ClarityTokens.radius_r10
                    color: ClarityTokens.surfaceRaised
                    border.width: taglineField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                    border.color: taglineField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator
                }
            }
        }

        // Bio / Description
        ColumnLayout {
            Layout.fillWidth: true
            spacing: ClarityTokens.space_s4

            Text {
                text: "Bio"
                color: ClarityTokens.textSecondary
                font.pixelSize: ClarityTokens.fontSize_caption
                font.weight: ClarityTokens.fontWeight_caption
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 88
                radius: ClarityTokens.radius_r10
                color: ClarityTokens.surfaceRaised
                border.width: bioField.activeFocus ? 1.5 : Clarity.hairline(Screen.devicePixelRatio)
                border.color: bioField.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

                Flickable {
                    anchors.fill: parent
                    anchors.margins: ClarityTokens.space_s8
                    contentWidth: width
                    contentHeight: bioField.implicitHeight
                    clip: true

                    TextArea {
                        id: bioField
                        objectName: "profileBioField"
                        width: parent.width
                        placeholderText: "Tell others what you work on"
                        color: ClarityTokens.textPrimary
                        placeholderTextColor: ClarityTokens.textTertiary
                        font.pixelSize: ClarityTokens.fontSize_bodySmall
                        wrapMode: TextArea.Wrap
                        padding: 0
                        background: null

                        ClaritySpellCheck {
                            objectName: "profileBioSpellCheck"
                            target: bioField
                        }
                    }
                }
            }
        }

        // Footer actions
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: ClarityTokens.space_s4

            Item { Layout.fillWidth: true }

            ClarityButton {
                variant: "ghost"
                implicitHeight: 34
                text: ClarityStrings.signinCancel
                onClicked: root.close()
            }

            ClarityButton {
                objectName: "profileSaveButton"
                variant: "primary"
                implicitHeight: 34
                enabled: displayNameField.text.trim().length > 0 && !root.isSaving && !root.isUploading
                text: ClarityStrings.mediaSave
                onClicked: {
                    if (root.appController) {
                        root.appController.updateMyProfile(
                            displayNameField.text,
                            taglineField.text,
                            bioField.text)
                    }
                    root.close()
                }
            }
        }
    }
}
