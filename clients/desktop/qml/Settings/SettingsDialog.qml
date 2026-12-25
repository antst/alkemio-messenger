import QtQuick 6.8
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Alkemio.Clarity

// Separate non-modal Clarity Settings Window (`Ctrl+,`, Slice 4 / WP-UI4):
// 780x620 standalone OS window with sidebar tabs: General, Notifications & Sounds, Folders,
// Privacy & Account, Advanced.
Window {
    id: root

    objectName: "settingsWindow"
    property var appController: null
    property string activeTab: "general" // "general" | "notifications" | "folders" | "privacy" | "advanced"
    property bool confirmSignOut: false
    readonly property bool opened: visible

    signal newFolderRequested()
    signal editFolderRequested(string folderId)
    signal editProfileRequested()

    readonly property var prefs: appController ? appController.preferences : ({})
    readonly property var myProfile: appController ? appController.myProfile : ({})
    readonly property var accountPrivacy: appController ? appController.accountPrivacy : ({})

    visible: false
    flags: Qt.Window
    modality: Qt.NonModal
    width: 780
    height: 620
    minimumWidth: 680
    minimumHeight: 520
    color: ClarityTokens.surfaceCanvas
    title: ClarityStrings.settingsTitle

    function openToTab(tabId) {
        activeTab = (tabId && tabId.length > 0) ? tabId : "general"
        confirmSignOut = false
        syncPrivacyTabData()
        show()
        if (appController && typeof appController.syncNativeWindowTheme === "function") {
            appController.syncNativeWindowTheme(root)
        }
        raise()
        requestActivate()
    }

    Connections {
        target: root.appController
        ignoreUnknownSignals: true
        function onAppearanceChanged() {
            if (root.visible && root.appController && typeof root.appController.syncNativeWindowTheme === "function") {
                root.appController.syncNativeWindowTheme(root)
            }
        }
    }

    function syncPrivacyTabData() {
        if (activeTab !== "privacy" || !appController) return
        if ((!myProfile || Object.keys(myProfile).length === 0) &&
            typeof appController.refreshMyProfile === "function") {
            appController.refreshMyProfile()
        }
        if (typeof appController.refreshAccountPrivacySettings === "function") {
            appController.refreshAccountPrivacySettings()
        }
    }

    onActiveTabChanged: syncPrivacyTabData()

    Shortcut {
        sequence: "Escape"
        context: Qt.WindowShortcut
        onActivated: root.close()
    }

    // Controlled Clarity Toggle primitive (visual state driven purely from reactive `isChecked`
    // binding so failed writes or external AppPreferencesChanged never drift out of sync).
    component ClarityToggle: AbstractButton {
        id: toggleBtn
        property bool isChecked: false
        checkable: false
        implicitWidth: 40
        implicitHeight: 22
        focusPolicy: Qt.StrongFocus
        Accessible.role: Accessible.CheckBox
        Accessible.checkable: true
        Accessible.checked: isChecked

        background: Rectangle {
            radius: height / 2
            color: toggleBtn.isChecked ? ClarityTokens.accent : ClarityTokens.surfaceRaised
            border.width: toggleBtn.activeFocus ? 2 : (toggleBtn.isChecked ? 0 : Clarity.hairline(Screen.devicePixelRatio))
            border.color: toggleBtn.activeFocus ? ClarityTokens.accent : ClarityTokens.separator

            Behavior on color {
                enabled: Clarity.fastMs > 0
                ColorAnimation { duration: Clarity.fastMs }
            }

            Rectangle {
                width: 18
                height: 18
                radius: 9
                y: 2
                x: toggleBtn.isChecked ? (parent.width - width - 2) : 2
                color: "#FFFFFF"

                Behavior on x {
                    enabled: Clarity.fastMs > 0
                    NumberAnimation { duration: Clarity.fastMs }
                }
            }
        }
    }

    component SettingToggleRow: RowLayout {
        property string label: ""
        property bool checked: false
        property bool rowEnabled: true
        signal toggledValue(bool value)

        Layout.fillWidth: true
        spacing: ClarityTokens.space_s12
        opacity: rowEnabled ? 1.0 : 0.45

        Text {
            Layout.fillWidth: true
            text: parent.label
            color: ClarityTokens.textPrimary
            font.pixelSize: ClarityTokens.fontSize_bodySmall
            wrapMode: Text.Wrap
        }

        ClarityToggle {
            enabled: parent.rowEnabled
            isChecked: parent.checked
            Accessible.name: parent.label
            onClicked: parent.toggledValue(!parent.checked)
        }
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Left Settings Sidebar (248 px so "Notifications & Sounds" renders completely un-elided)
        Rectangle {
            Layout.preferredWidth: 248
            Layout.fillHeight: true
            color: ClarityTokens.surfaceSidebar

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: ClarityTokens.space_s16
                spacing: ClarityTokens.space_s8

                Text {
                    text: ClarityStrings.settingsTitle
                    color: ClarityTokens.textPrimary
                    font.pixelSize: ClarityTokens.fontSize_title
                    font.weight: ClarityTokens.fontWeight_title
                    Layout.bottomMargin: ClarityTokens.space_s8
                }

                Repeater {
                    model: [
                        { id: "general", label: ClarityStrings.settingsTabGeneral, icon: ClarityIcons.navSettings },
                        { id: "notifications", label: ClarityStrings.settingsTabNotifications, icon: ClarityIcons.navActivity },
                        { id: "folders", label: ClarityStrings.settingsTabFolders, icon: ClarityIcons.actionFolder },
                        { id: "privacy", label: ClarityStrings.settingsTabPrivacy, icon: ClarityIcons.statusLock },
                        { id: "advanced", label: ClarityStrings.settingsTabAdvanced, icon: ClarityIcons.actionFilter }
                    ]

                    Rectangle {
                        required property var modelData
                        readonly property bool isActive: root.activeTab === modelData.id
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        radius: ClarityTokens.radius_r10
                        color: isActive
                               ? ClarityTokens.surfaceSelected
                               : (tabMouse.containsMouse ? ClarityTokens.surfaceHover : "transparent")

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: ClarityTokens.space_s12
                            anchors.rightMargin: ClarityTokens.space_s12
                            spacing: ClarityTokens.space_s8

                            ClarityIcon {
                                iconUrl: modelData.icon
                                size: 15
                                color: isActive ? ClarityTokens.accent : ClarityTokens.textSecondary
                            }

                            Text {
                                Layout.fillWidth: true
                                text: modelData.label
                                color: isActive ? ClarityTokens.accent : ClarityTokens.textPrimary
                                font.pixelSize: ClarityTokens.fontSize_bodySmall
                                font.weight: isActive ? Font.DemiBold : Font.Normal
                                elide: Text.ElideRight
                            }
                        }

                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.activeTab = modelData.id
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }

            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Clarity.hairline(Screen.devicePixelRatio)
                color: ClarityTokens.separator
            }
        }

        // Right Settings Content Area
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // Top bar with section title + Close button
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 52

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: ClarityTokens.space_s20
                    anchors.rightMargin: ClarityTokens.space_s12

                    Text {
                        objectName: "settingsActiveTabTitle"
                        Layout.fillWidth: true
                        text: {
                            if (root.activeTab === "notifications") return ClarityStrings.settingsTabNotifications
                            if (root.activeTab === "folders") return ClarityStrings.settingsTabFolders
                            if (root.activeTab === "privacy") return ClarityStrings.settingsTabPrivacy
                            if (root.activeTab === "advanced") return ClarityStrings.settingsTabAdvanced
                            return ClarityStrings.settingsTabGeneral
                        }
                        color: ClarityTokens.textPrimary
                        font.pixelSize: ClarityTokens.fontSize_title
                        font.weight: ClarityTokens.fontWeight_title
                    }

                    ClarityButton {
                        variant: "icon"
                        iconSource: ClarityIcons.actionClose
                        accessibleLabel: ClarityStrings.inspectorClose
                        onClicked: root.close()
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

            // Tab Content Scroll Area
            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentWidth: width
                contentHeight: contentStack.implicitHeight + ClarityTokens.space_s32
                clip: true

                Item {
                    id: contentStack
                    width: parent.width - ClarityTokens.space_s20 * 2
                    x: ClarityTokens.space_s20
                    y: ClarityTokens.space_s16
                    implicitHeight: {
                        if (root.activeTab === "notifications") return notificationsTab.implicitHeight
                        if (root.activeTab === "folders") return foldersTab.implicitHeight
                        if (root.activeTab === "privacy") return privacyTab.implicitHeight
                        if (root.activeTab === "advanced") return advancedTab.implicitHeight
                        return generalTab.implicitHeight
                    }

                    // 1. GENERAL TAB
                    ColumnLayout {
                        id: generalTab
                        visible: root.activeTab === "general"
                        width: parent.width
                        spacing: ClarityTokens.space_s16

                        // Appearance segmented control
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Text {
                                text: ClarityStrings.settingsAppearance
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: ClarityTokens.fontWeight_caption
                            }

                            RowLayout {
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: [
                                        { id: "system", label: ClarityStrings.settingsAppearanceSystem },
                                        { id: "light", label: ClarityStrings.settingsAppearanceLight },
                                        { id: "dark", label: ClarityStrings.settingsAppearanceDark }
                                    ]

                                    ClarityPill {
                                        required property var modelData
                                        text: modelData.label
                                        selected: (root.prefs.appearance || "system") === modelData.id
                                        onClicked: if (root.appController) root.appController.updatePreference("appearance", modelData.id)
                                    }
                                }
                            }
                        }

                        // Send message with
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Text {
                                text: ClarityStrings.settingsSendKey
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: ClarityTokens.fontWeight_caption
                            }

                            RowLayout {
                                spacing: ClarityTokens.space_s8

                                ClarityPill {
                                    text: ClarityStrings.settingsSendKeyEnter
                                    selected: (root.prefs.sendKey || "enter") === "enter"
                                    onClicked: if (root.appController) root.appController.updatePreference("sendKey", "enter")
                                }
                                ClarityPill {
                                    text: ClarityStrings.settingsSendKeyModifier.replace("⌘/", "")
                                    selected: root.prefs.sendKey === "modifier_enter"
                                    onClicked: if (root.appController) root.appController.updatePreference("sendKey", "modifier_enter")
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsShowLinkPreviews
                            checked: root.prefs.showLinkPreviews !== undefined ? root.prefs.showLinkPreviews : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("showLinkPreviews", v) }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsShowArchivedChats
                            checked: Boolean(root.prefs.showArchivedChats)
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("showArchivedChats", v) }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsCloseToTray.replace("menu bar / ", "")
                            checked: root.prefs.closeToTray !== undefined ? root.prefs.closeToTray : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("closeToTray", v) }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsLaunchAtLogin
                            checked: Boolean(root.prefs.launchAtLogin)
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("launchAtLogin", v) }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        // Experimental section (`experimentalSpacesEnabled`, default OFF)
                        Text {
                            objectName: "settingsExperimentalHeader"
                            textFormat: Text.PlainText
                            text: ClarityStrings.settingsExperimentalHeader
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: ClarityTokens.fontWeight_caption
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            SettingToggleRow {
                                id: expSpacesToggle
                                objectName: "settingsExperimentalSpacesToggle"
                                Layout.fillWidth: true
                                label: ClarityStrings.settingsExperimentalSpaces
                                checked: Boolean(root.prefs.experimentalSpacesEnabled)
                                onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("experimentalSpacesEnabled", v) }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Rectangle {
                                objectName: "settingsExperimentalBadge"
                                radius: ClarityTokens.radius_capsule
                                color: ClarityTokens.surfaceSelected
                                border.width: Clarity.hairline(Screen.devicePixelRatio)
                                border.color: ClarityTokens.accent
                                implicitHeight: 18
                                implicitWidth: expBadgeTxt.implicitWidth + ClarityTokens.space_s12
                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: 1

                                Text {
                                    id: expBadgeTxt
                                    anchors.centerIn: parent
                                    textFormat: Text.PlainText
                                    text: ClarityStrings.settingsExperimentalBadge
                                    color: ClarityTokens.accentText
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                }
                            }

                            Text {
                                objectName: "settingsExperimentalSpacesNote"
                                Layout.fillWidth: true
                                textFormat: Text.PlainText
                                text: ClarityStrings.settingsExperimentalSpacesNote
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                wrapMode: Text.Wrap
                            }
                        }
                    }

                    // 2. NOTIFICATIONS & SOUNDS TAB (App-Local)
                    ColumnLayout {
                        id: notificationsTab
                        visible: root.activeTab === "notifications"
                        width: parent.width
                        spacing: ClarityTokens.space_s16

                        // Calm local-only explanation banner
                        Rectangle {
                            Layout.fillWidth: true
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator
                            implicitHeight: localNoteRow.implicitHeight + ClarityTokens.space_s16

                            RowLayout {
                                id: localNoteRow
                                anchors.fill: parent
                                anchors.margins: ClarityTokens.space_s12
                                spacing: ClarityTokens.space_s8

                                ClarityIcon {
                                    Layout.alignment: Qt.AlignTop
                                    iconUrl: ClarityIcons.messageInfo
                                    size: 15
                                    color: ClarityTokens.accent
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: ClarityStrings.settingsNotificationsLocalNote
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    wrapMode: Text.Wrap
                                }
                            }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsNotificationsEnabled
                            checked: root.prefs.notificationsEnabled !== undefined ? root.prefs.notificationsEnabled : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("notificationsEnabled", v) }
                        }

                        // Notify me for
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8
                            opacity: root.prefs.notificationsEnabled === false ? 0.45 : 1.0

                            Text {
                                text: ClarityStrings.settingsNotificationsScope
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: ClarityTokens.fontWeight_caption
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: [
                                        { id: "all", label: ClarityStrings.settingsNotificationsScopeAll },
                                        { id: "mentions", label: ClarityStrings.settingsNotificationsScopeMentions },
                                        { id: "off", label: ClarityStrings.settingsNotificationsScopeOff }
                                    ]

                                    ClarityPill {
                                        required property var modelData
                                        text: modelData.label
                                        selected: (root.prefs.notificationScope || "all") === modelData.id
                                        onClicked: if (root.appController) root.appController.updatePreference("notificationScope", modelData.id)
                                    }
                                }
                            }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsNotificationsShowPreview
                            rowEnabled: root.prefs.notificationsEnabled !== false
                            checked: root.prefs.showMessagePreview !== undefined ? root.prefs.showMessagePreview : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("showMessagePreview", v) }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsNotificationsPlaySound
                            checked: root.prefs.playSound !== undefined ? root.prefs.playSound : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("playSound", v) }
                        }

                        // Sound selector + Preview button
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8
                            opacity: root.prefs.playSound === false ? 0.45 : 1.0

                            RowLayout {
                                Layout.fillWidth: true

                                Text {
                                    Layout.fillWidth: true
                                    text: ClarityStrings.settingsNotificationsSound
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: ClarityTokens.fontWeight_caption
                                }

                                ClarityButton {
                                    objectName: "previewSoundButton"
                                    variant: "secondary"
                                    implicitHeight: 28
                                    iconSource: ClarityIcons.composerAudio
                                    text: ClarityStrings.settingsNotificationsPreviewSound
                                    enabled: root.prefs.playSound !== false && (root.prefs.sound || "default") !== "none"
                                    onClicked: {
                                        if (root.appController) {
                                            root.appController.previewNotificationSound(root.prefs.sound || "default")
                                        }
                                    }
                                }
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                Repeater {
                                    model: [
                                        { id: "default", label: ClarityStrings.settingsNotificationsSoundDefault },
                                        { id: "pop", label: ClarityStrings.settingsNotificationsSoundPop },
                                        { id: "bell", label: ClarityStrings.settingsNotificationsSoundBell },
                                        { id: "soft", label: ClarityStrings.settingsNotificationsSoundSoft },
                                        { id: "none", label: ClarityStrings.settingsNotificationsSoundNone }
                                    ]

                                    ClarityPill {
                                        required property var modelData
                                        text: modelData.label
                                        selected: (root.prefs.sound || "default") === modelData.id
                                        onClicked: if (root.appController) root.appController.updatePreference("sound", modelData.id)
                                    }
                                }
                            }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsNotificationsSoundOpenChat
                            rowEnabled: root.prefs.playSound !== false
                            checked: Boolean(root.prefs.playSoundInOpenChat)
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("playSoundInOpenChat", v) }
                        }

                        SettingToggleRow {
                            label: ClarityStrings.settingsNotificationsMuteInCall
                            rowEnabled: root.prefs.playSound !== false
                            checked: root.prefs.muteSoundsInCall !== undefined ? root.prefs.muteSoundsInCall : true
                            onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("muteSoundsInCall", v) }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        // App icon badge mode
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s8

                            Text {
                                text: ClarityStrings.settingsBadgeMode
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: ClarityTokens.fontWeight_caption
                            }

                            Flow {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Repeater {
                                    model: [
                                        { id: "messages", label: ClarityStrings.settingsBadgeModeMessages },
                                        { id: "chats", label: ClarityStrings.settingsBadgeModeChats },
                                        { id: "off", label: ClarityStrings.settingsBadgeModeOff }
                                    ]

                                    ClarityPill {
                                        required property var modelData
                                        text: modelData.label
                                        selected: (root.prefs.badgeMode || "messages") === modelData.id
                                        onClicked: if (root.appController) root.appController.updatePreference("badgeMode", modelData.id)
                                    }
                                }
                            }
                        }
                    }

                    // 3. FOLDERS TAB
                    ColumnLayout {
                        id: foldersTab
                        visible: root.activeTab === "folders"
                        width: parent.width
                        spacing: ClarityTokens.space_s8

                        property int folderRefreshEpoch: 0

                        Connections {
                            target: (root.appController && root.appController.folders &&
                                     !Array.isArray(root.appController.folders))
                                    ? root.appController.folders : null
                            enabled: target !== null
                            ignoreUnknownSignals: true
                            function onCountChanged() { foldersTab.folderRefreshEpoch += 1 }
                            function onModelReset() { foldersTab.folderRefreshEpoch += 1 }
                        }

                        function moveFolderRow(fromIdx, delta) {
                            if (!root.appController || !root.appController.folders) return
                            const ids = root.appController.folders.orderedFolderIds()
                            const toIdx = fromIdx + delta
                            if (!ids || fromIdx < 0 || toIdx < 0 || fromIdx >= ids.length || toIdx >= ids.length) return
                            const copy = ids.slice()
                            const item = copy.splice(fromIdx, 1)[0]
                            copy.splice(toIdx, 0, item)
                            root.appController.reorderChatFolders(copy)
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Reorder built-in and custom folders. Drag chips in the sidebar or move them here.")
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_secondary
                            wrapMode: Text.Wrap
                        }

                        Repeater {
                            id: allFoldersRepeater
                            model: {
                                void foldersTab.folderRefreshEpoch
                                return (root.appController && root.appController.folders &&
                                        typeof root.appController.folders.allFoldersList === "function")
                                       ? root.appController.folders.allFoldersList() : []
                            }

                            Rectangle {
                                required property int index
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 46
                                radius: ClarityTokens.radius_r10
                                color: ClarityTokens.surfaceRaised

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: ClarityTokens.space_s12
                                    anchors.rightMargin: ClarityTokens.space_s8
                                    spacing: ClarityTokens.space_s8

                                    Text {
                                        visible: Boolean(modelData.iconEmoji && modelData.iconEmoji.length > 0)
                                        text: modelData.iconEmoji || ""
                                        font.family: "Noto Color Emoji"
                                        font.pixelSize: 16
                                    }

                                    ClarityIcon {
                                        visible: !modelData.iconEmoji || modelData.iconEmoji.length === 0
                                        iconUrl: ClarityIcons.actionFolder
                                        size: 16
                                        color: ClarityTokens.textSecondary
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.title || ""
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                        elide: Text.ElideRight
                                    }

                                    ClarityPill {
                                        visible: !Boolean(modelData.isCustom)
                                        text: qsTr("Built-in")
                                    }

                                    ClarityButton {
                                        variant: "ghost"
                                        implicitWidth: 28
                                        implicitHeight: 28
                                        enabled: index > 0
                                        text: "↑"
                                        accessibleLabel: qsTr("Move folder up")
                                        onClicked: foldersTab.moveFolderRow(index, -1)
                                    }

                                    ClarityButton {
                                        variant: "ghost"
                                        implicitWidth: 28
                                        implicitHeight: 28
                                        enabled: index + 1 < allFoldersRepeater.count
                                        text: "↓"
                                        accessibleLabel: qsTr("Move folder down")
                                        onClicked: foldersTab.moveFolderRow(index, 1)
                                    }

                                    ClarityButton {
                                        visible: Boolean(modelData.isCustom)
                                        variant: "ghost"
                                        implicitHeight: 30
                                        text: ClarityStrings.foldersEditFolder
                                        onClicked: {
                                            root.close()
                                            root.editFolderRequested(modelData.folderId)
                                        }
                                    }

                                    ClarityButton {
                                        visible: Boolean(modelData.isCustom)
                                        variant: "icon"
                                        iconSource: ClarityIcons.messageDelete
                                        accessibleLabel: ClarityStrings.foldersDeleteFolder
                                        onClicked: if (root.appController) root.appController.deleteFolder(modelData.folderId)
                                    }
                                }
                            }
                        }

                        ClarityButton {
                            variant: "secondary"
                            implicitHeight: 34
                            iconSource: ClarityIcons.actionFolderPlus
                            text: ClarityStrings.foldersNewFolder
                            onClicked: {
                                root.close()
                                root.newFolderRequested()
                            }
                        }
                    }

                    // 4. PRIVACY & ACCOUNT TAB (Own Profile Card + This App + Alkemio Account Privacy)
                    ColumnLayout {
                        id: privacyTab
                        objectName: "privacyAccountTab"
                        visible: root.activeTab === "privacy"
                        width: parent.width
                        spacing: ClarityTokens.space_s16

                        // Own Profile Header Card
                        Rectangle {
                            objectName: "settingsProfileHeaderCard"
                            Layout.fillWidth: true
                            implicitHeight: profileCardRow.implicitHeight + ClarityTokens.space_s24
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised
                            border.width: Clarity.hairline(Screen.devicePixelRatio)
                            border.color: ClarityTokens.separator

                            RowLayout {
                                id: profileCardRow
                                anchors.fill: parent
                                anchors.margins: ClarityTokens.space_s12
                                spacing: ClarityTokens.space_s12

                                ClarityAvatar {
                                    size: 48
                                    mxcUri: (root.myProfile && root.myProfile.avatarMxcUri) ? root.myProfile.avatarMxcUri : ""
                                    monogram: (root.myProfile && root.myProfile.avatarMonogram) ? root.myProfile.avatarMonogram : "AM"
                                    colorIndex: (root.myProfile && root.myProfile.avatarColorIndex !== undefined) ? root.myProfile.avatarColorIndex : 0
                                    ringColor: ClarityTokens.surfaceRaised
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s2

                                    Text {
                                        Layout.fillWidth: true
                                        text: (root.myProfile && root.myProfile.displayName)
                                              ? root.myProfile.displayName : "Alex Mercer"
                                        color: ClarityTokens.textPrimary
                                        font.pixelSize: ClarityTokens.fontSize_rowTitle
                                        font.weight: ClarityTokens.fontWeight_rowTitle
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        visible: text.length > 0
                                        Layout.fillWidth: true
                                        text: {
                                            const h = (root.myProfile && root.myProfile.handle) ? ("@" + root.myProfile.handle) : ""
                                            const t = (root.myProfile && root.myProfile.tagline) ? root.myProfile.tagline : ""
                                            if (h.length > 0 && t.length > 0) return h + " · " + t
                                            return h.length > 0 ? h : t
                                        }
                                        color: ClarityTokens.textSecondary
                                        font.pixelSize: ClarityTokens.fontSize_secondary
                                        elide: Text.ElideRight
                                    }
                                }

                                ClarityButton {
                                    objectName: "settingsEditProfileBtn"
                                    variant: "secondary"
                                    implicitHeight: 32
                                    text: ClarityStrings.profileEdit
                                    onClicked: root.editProfileRequested()
                                }
                            }
                        }

                        // Section 1: This App (device-local messaging privacy)
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s12

                            Text {
                                text: "This App"
                                color: ClarityTokens.textSecondary
                                font.pixelSize: ClarityTokens.fontSize_caption
                                font.weight: ClarityTokens.fontWeight_caption
                            }

                            SettingToggleRow {
                                label: ClarityStrings.settingsPrivacyReadReceipts
                                checked: root.prefs.sendReadReceipts !== undefined ? root.prefs.sendReadReceipts : true
                                onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("sendReadReceipts", v) }
                            }

                            SettingToggleRow {
                                label: ClarityStrings.settingsPrivacyTypingIndicators
                                checked: root.prefs.sendTypingIndicators !== undefined ? root.prefs.sendTypingIndicators : true
                                onToggledValue: (v) => { if (root.appController) root.appController.updatePreference("sendTypingIndicators", v) }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        // Section 2: Alkemio Account Privacy (synced with Alkemio account across web & apps)
                        ColumnLayout {
                            objectName: "accountPrivacySection"
                            Layout.fillWidth: true
                            spacing: ClarityTokens.space_s12

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s4

                                Text {
                                    text: ClarityStrings.settingsAccountContactabilityHeader
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: ClarityTokens.fontWeight_caption
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: ClarityStrings.settingsAccountContactabilityNote
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    wrapMode: Text.Wrap
                                }
                            }

                            // Who can start a chat with me -> Anyone on Alkemio | Nobody
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Text {
                                    text: ClarityStrings.settingsAccountWhoCanMessage
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                }

                                RowLayout {
                                    spacing: ClarityTokens.space_s8

                                    Repeater {
                                        model: [
                                            { id: "any_registered", label: ClarityStrings.settingsAccountContactAnyone },
                                            { id: "nobody", label: ClarityStrings.settingsAccountContactNobody }
                                        ]

                                        ClarityPill {
                                            required property var modelData
                                            text: modelData.label
                                            selected: ((root.accountPrivacy && root.accountPrivacy.chatContact) || "any_registered") === modelData.id
                                            onClicked: if (root.appController) root.appController.updateAccountPrivacySetting("chatContact", modelData.id)
                                        }
                                    }
                                }
                            }

                            // Allow others to contact me by email
                            SettingToggleRow {
                                label: ClarityStrings.settingsAccountAllowEmailContact
                                checked: (root.accountPrivacy && root.accountPrivacy.allowEmailContact !== undefined)
                                         ? root.accountPrivacy.allowEmailContact : true
                                onToggledValue: (v) => { if (root.appController) root.appController.updateAccountPrivacySetting("allowEmailContact", v) }
                            }

                            // Profile visibility -> Public | Signed-in members | Shared spaces only
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: ClarityTokens.space_s8

                                Text {
                                    text: ClarityStrings.settingsAccountProfileVisibility
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                }

                                Flow {
                                    Layout.fillWidth: true
                                    spacing: ClarityTokens.space_s8

                                    Repeater {
                                        model: [
                                            { id: "public", label: ClarityStrings.settingsAccountVisibilityPublic },
                                            { id: "registered", label: ClarityStrings.settingsAccountVisibilityRegistered },
                                            { id: "members", label: ClarityStrings.settingsAccountVisibilityMembers }
                                        ]

                                        ClarityPill {
                                            required property var modelData
                                            text: modelData.label
                                            selected: ((root.accountPrivacy && root.accountPrivacy.profileVisibility) || "registered") === modelData.id
                                            onClicked: if (root.appController) root.appController.updateAccountPrivacySetting("profileVisibility", modelData.id)
                                        }
                                    }
                                }
                            }

                            // Show contribution roles publicly
                            SettingToggleRow {
                                label: ClarityStrings.settingsAccountShowRoles
                                checked: (root.accountPrivacy && root.accountPrivacy.showContributionRolesPublicly !== undefined)
                                         ? root.accountPrivacy.showContributionRolesPublicly : true
                                onToggledValue: (v) => { if (root.appController) root.appController.updateAccountPrivacySetting("showContributionRolesPublicly", v) }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: Clarity.hairline(Screen.devicePixelRatio)
                            color: ClarityTokens.separator
                        }

                        ClarityButton {
                            objectName: "settingsSignOutButton"
                            visible: !root.confirmSignOut
                            variant: "ghost"
                            destructive: true
                            implicitHeight: 34
                            iconSource: ClarityIcons.statusLogOut
                            text: ClarityStrings.signinSignOut
                            onClicked: root.confirmSignOut = true
                        }

                        ClarityCard {
                            visible: root.confirmSignOut
                            Layout.fillWidth: true
                            implicitHeight: confirmCol.implicitHeight + ClarityTokens.space_s24
                            surfaceColor: ClarityTokens.surfaceRaised
                            cornerRadius: ClarityTokens.radius_r10

                            ColumnLayout {
                                id: confirmCol
                                anchors.fill: parent
                                anchors.margins: ClarityTokens.space_s12
                                spacing: ClarityTokens.space_s8

                                Text {
                                    text: ClarityStrings.settingsSignOutTitle
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_rowTitle
                                    font.weight: ClarityTokens.fontWeight_rowTitle
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: ClarityStrings.settingsSignOutMessage
                                    color: ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_secondary
                                    wrapMode: Text.Wrap
                                }

                                RowLayout {
                                    spacing: ClarityTokens.space_s8

                                    ClarityButton {
                                        variant: "ghost"
                                        text: ClarityStrings.signinCancel
                                        onClicked: root.confirmSignOut = false
                                    }

                                    ClarityButton {
                                        variant: "danger"
                                        text: ClarityStrings.signinSignOut
                                        onClicked: {
                                            root.close()
                                            if (root.appController) root.appController.signOut()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 5. ADVANCED TAB
                    ColumnLayout {
                        id: advancedTab
                        visible: root.activeTab === "advanced"
                        width: parent.width
                        spacing: ClarityTokens.space_s12

                        Text {
                            text: ClarityStrings.settingsAlkemioServer
                            color: ClarityTokens.textSecondary
                            font.pixelSize: ClarityTokens.fontSize_caption
                            font.weight: ClarityTokens.fontWeight_caption
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 40
                            radius: ClarityTokens.radius_r10
                            color: ClarityTokens.surfaceRaised

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: ClarityTokens.space_s12
                                anchors.rightMargin: ClarityTokens.space_s12

                                Text {
                                    Layout.fillWidth: true
                                    text: root.appController ? root.appController.serverUrl : "https://alkem.io"
                                    color: ClarityTokens.textPrimary
                                    font.pixelSize: ClarityTokens.fontSize_bodySmall
                                }

                                Text {
                                    text: (root.appController && root.appController.isConnected)
                                          ? ClarityStrings.settingsConnectionConnected
                                          : ClarityStrings.settingsConnectionOffline
                                    color: (root.appController && root.appController.isConnected)
                                           ? ClarityTokens.success : ClarityTokens.textSecondary
                                    font.pixelSize: ClarityTokens.fontSize_caption
                                    font.weight: Font.Medium
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
