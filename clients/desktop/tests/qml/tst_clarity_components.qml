import QtQuick 6.8
import QtQuick.Controls
import QtTest
import Alkemio.Clarity
import Alkemio.App

Item {
    id: testRoot
    width: 960
    height: 640

    QtObject {
        id: mockApp
        property string authState: "signed_out"
        property string serverUrl: "https://alkem.io"
        property string serverHost: "alkem.io"
        property bool isCustomServer: false
        property int beginSignInCalls: 0
        property int cancelSignInCalls: 0
        property string selectedFolderId: "all"
        property string composerText: ""
        property string replyingToMessageId: ""
        property string replyingToSender: ""
        property string replyingToSnippet: ""
        property string editingMessageId: ""
        property string editingInitialText: ""
        property string lastSubmittedText: ""
        property int activatedSwitcherIndex: -1
        property string lastSwitcherQuery: ""
        signal composerActionChanged()

        property var folders: [
            { folderId: "all", kind: "all", title: "All", iconEmoji: "", isCustom: false, showsUnreadCount: true, unreadChatCount: 0, mutedUnreadChatCount: 0 },
            { folderId: "unread", kind: "unread", title: "Unread", iconEmoji: "", isCustom: false, showsUnreadCount: true, unreadChatCount: 2, mutedUnreadChatCount: 0 },
            { folderId: "folder-launch", kind: "custom", title: "Launch", iconEmoji: "🚀", isCustom: true, showsUnreadCount: true, unreadChatCount: 1, mutedUnreadChatCount: 0 }
        ]
        property var quickSwitcher: [
            { kind: "folder", itemId: "folder-launch", title: "Launch", subtitle: "Folder", avatarMxc: "", avatarMonogram: "", avatarColorIndex: 0, iconEmoji: "🚀", unreadCount: 1, isMuted: false },
            { kind: "chat", itemId: "room-maya", title: "Maya Lin", subtitle: "See you at 3", avatarMxc: "", avatarMonogram: "ML", avatarColorIndex: 1, iconEmoji: "", unreadCount: 2, isMuted: false }
        ]

        function selectFolder(fid) { selectedFolderId = fid }
        function searchQuickSwitcher(q) { lastSwitcherQuery = q }
        function activateQuickSwitcherIndex(idx) { activatedSwitcherIndex = idx }
        function cancelComposerAction() {
            replyingToMessageId = ""
            replyingToSender = ""
            replyingToSnippet = ""
            editingMessageId = ""
            editingInitialText = ""
            composerActionChanged()
        }
        function submitComposerText(txt) {
            lastSubmittedText = txt
            cancelComposerAction()
        }

        function beginSignIn() {
            beginSignInCalls += 1
            authState = "waiting_in_browser"
        }
        function cancelSignIn() {
            cancelSignInCalls += 1
            authState = "signed_out"
        }
        function reopenSignInBrowser() {}
        function setCustomServerUrl(raw) {
            const trimmed = raw.trim()
            if (!trimmed.startsWith("https://")) {
                return "Enter a valid https:// server address."
            }
            serverUrl = trimmed
            serverHost = trimmed.replace("https://", "").split("/")[0]
            isCustomServer = (serverUrl !== "https://alkem.io")
            return ""
        }
        function resetServerToDefault() {
            serverUrl = "https://alkem.io"
            serverHost = "alkem.io"
            isCustomServer = false
        }
    }

    SignInView {
        id: signInView
        anchors.fill: parent
        appController: mockApp
    }

    ClarityButton {
        id: a11yBtn
        variant: "icon"
        iconSource: ClarityIcons.actionSearch
        accessibleLabel: ClarityStrings.headerSearchInChat
    }

    ClarityIcon {
        id: lucideIconProbe
        iconUrl: ClarityIcons.navChats
        size: 18
    }

    ClarityFlyout {
        id: flyout
        width: 240
        height: 120
    }

    HoverToolbar {
        id: hoverBar
    }

    ReactorFlyout {
        id: reactorFlyout
    }

    MediaLightboxOverlay {
        id: lightbox
    }

    MediaCard {
        id: voiceCardProbe
        mediaId: "voice-1"
        mediaKind: "audio"
        isVoiceNote: true
        filename: "voice-note.ogg"
        friendlyLabel: "Voice message"
        durationMs: 154000
    }

    MediaCard {
        id: fileCardProbe
        mediaId: "file-1"
        mediaKind: "file"
        filename: "Q4-Design-Architecture.pdf"
        friendlyLabel: "PDF"
        sizeBytes: 1258291
    }

    FolderStrip {
        id: folderStripProbe
        width: 320
        appController: mockApp
    }

    QuickSwitcherOverlay {
        id: quickSwitcherProbe
        appController: mockApp
    }

    ComposerBar {
        id: composerProbe
        width: 640
        z: 10
        appController: mockApp
    }

    TestCase {
        name: "ClarityComponentsAndSignIn"
        when: windowShown

        function test_generated_clarity_tokens_light_and_dark() {
            ClarityTokens.dark = false
            ClarityTokens.highContrast = false
            compare(ClarityTokens.surfaceCanvas.toString(), "#ffffff")
            compare(ClarityTokens.accent.toString(), "#0b7285")
            compare(ClarityTokens.textOnAccent.toString(), "#ffffff")
            compare(ClarityTokens.layout_textMeasure, 680)
            compare(ClarityTokens.layout_railWidth, 64)

            ClarityTokens.dark = true
            compare(ClarityTokens.surfaceCanvas.toString(), "#1c1e22")
            compare(ClarityTokens.accent.toString(), "#2ec4da")
            compare(ClarityTokens.textOnAccent.toString(), "#062a31")
            ClarityTokens.dark = false
        }

        function test_lucide_svg_icon_resources_load() {
            compare(ClarityIcons.navChats, "qrc:/Alkemio/icons/lucide/message-circle.svg")
            compare(lucideIconProbe.status, Image.Ready)
            compare(lucideIconProbe.width, 18)
        }

        function test_button_has_accessible_name_and_role() {
            compare(a11yBtn.Accessible.role, Accessible.Button)
            compare(a11yBtn.Accessible.name, ClarityStrings.headerSearchInChat)
        }

        function test_flyout_clamps_inside_window_with_8px_margin() {
            const p1 = flyout.clampPosition(900, 600, 240, 120, 960, 640)
            verify(p1.x <= 960 - 240 - 8)
            verify(p1.y <= 640 - 120 - 8)
            verify(p1.x >= 8)
            verify(p1.y >= 8)

            const p2 = flyout.clampPosition(-50, -30, 240, 120, 960, 640)
            compare(p2.x, 8)
            compare(p2.y, 8)
        }

        function test_signin_zero_config_and_custom_server_chip() {
            mockApp.authState = "signed_out"
            mockApp.resetServerToDefault()

            const title = findChild(signInView, "signInTitleText")
            compare(title.text, ClarityStrings.signinTitle)

            const chip = findChild(signInView, "customServerChip")
            compare(chip.visible, false)

            const primaryBtn = findChild(signInView, "signInPrimaryButton")
            mouseClick(primaryBtn)
            compare(mockApp.authState, "waiting_in_browser")
            compare(mockApp.beginSignInCalls, 1)

            const cancelBtn = findChild(signInView, "cancelSignInButton")
            mouseClick(cancelBtn)
            compare(mockApp.authState, "signed_out")
            compare(mockApp.cancelSignInCalls, 1)

            compare(mockApp.setCustomServerUrl("https://acc.alkem.io"), "")
            compare(chip.visible, true)
            mockApp.resetServerToDefault()
            compare(chip.visible, false)
        }

        function test_hover_toolbar_non_colliding_position() {
            const pNormal = hoverBar.computeToolbarPosition(160, 900, 210, 34)
            compare(pNormal.x, 900 - 210 - ClarityTokens.layout_rowGutter)
            compare(pNormal.y, 160 - 17)

            const pTop = hoverBar.computeToolbarPosition(4, 900, 210, 34)
            verify(pTop.y >= ClarityTokens.space_s4)
        }

        function test_reactor_flyout_tabs_and_clamped_height() {
            const sample = [
                { emoji: "👍", displayName: "You", isSelf: true, monogram: "AM", colorIndex: 0 },
                { emoji: "👍", displayName: "Maya Lin", isSelf: false, monogram: "ML", colorIndex: 1 },
                { emoji: "🔥", displayName: "Liam Patel", isSelf: false, monogram: "LP", colorIndex: 2 }
            ]
            reactorFlyout.reactors = sample
            reactorFlyout.selectedTab = "all"
            compare(reactorFlyout.width, ClarityTokens.layout_reactionPopoverWidth)
            compare(reactorFlyout.emojiTabs.length, 3)
            compare(reactorFlyout.filteredReactors.length, 3)
            compare(reactorFlyout.visibleRowCount, 3)

            reactorFlyout.selectedTab = "🔥"
            compare(reactorFlyout.filteredReactors.length, 1)
            compare(reactorFlyout.visibleRowCount, 3)
        }

        function test_lightbox_fit_zoom_and_carousel() {
            const largeFit = lightbox.computeFitScale(2400, 1600, 960, 640)
            verify(largeFit < 1.0 && largeFit > 0.2)
            verify(2400 * largeFit <= 960)
            verify(1600 * largeFit <= 640)

            compare(lightbox.computeFitScale(200, 150, 960, 640), 1.0)

            lightbox.openAt([
                { source: "", width: 2400, height: 1600, senderName: "Maya Lin", dateText: "Today" },
                { source: "", width: 1200, height: 800, senderName: "Liam Patel", dateText: "Yesterday" }
            ], 0)
            compare(lightbox.open, true)
            compare(lightbox.currentIndex, 0)
            verify(lightbox.zoomScale < 1.0)

            lightbox.toggleFitAndActual()
            compare(lightbox.zoomScale, 1.0)

            lightbox.stepCarousel(1)
            compare(lightbox.currentIndex, 1)
            verify(lightbox.zoomScale <= 1.0)

            lightbox.close()
            compare(lightbox.open, false)
        }

        function test_media_playback_controller_and_cards() {
            // Duration formatting handles both mm:ss and hour-long h:mm:ss
            compare(MediaPlaybackController.formatDuration(154000), "02:34")
            compare(MediaPlaybackController.formatDuration(3909000), "1:05:09")
            compare(MediaPlaybackController.formatFileSize(1258291), "1.2 MB")

            // Playback speed cycles 1x -> 1.5x -> 2x -> 1x
            MediaPlaybackController.playbackSpeed = 1.0
            compare(MediaPlaybackController.speedLabel(), "1×")
            compare(MediaPlaybackController.cycleSpeed(), 1.5)
            compare(MediaPlaybackController.speedLabel(), "1.5×")
            compare(MediaPlaybackController.cycleSpeed(), 2.0)
            compare(MediaPlaybackController.speedLabel(), "2×")
            compare(MediaPlaybackController.cycleSpeed(), 1.0)

            // Voice card shows "Voice message" and duration, NEVER a raw MIME type
            const voiceTitle = findChild(voiceCardProbe, "audioTitleText")
            const voiceDur = findChild(voiceCardProbe, "audioDurationText")
            compare(voiceTitle.text, ClarityStrings.mediaVoiceMessage)
            compare(voiceDur.text, "02:34")
            verify(voiceDur.text.indexOf("/") === -1)

            // File card shows friendly label + size
            const fileMeta = findChild(fileCardProbe, "fileCardMeta")
            compare(fileMeta.text, "PDF · 1.2 MB")

            // Reserved visual size respects max 420x320 while preserving aspect ratio
            const sz = voiceCardProbe.computeReservedSize(1280, 720, 420, 320)
            compare(sz.width, 420)
            compare(sz.height, 236)
        }

        function test_folder_strip_and_quick_switcher_overlay() {
            compare(folderStripProbe.selectedFolderId, "all")
            mockApp.selectFolder("folder-launch")
            compare(folderStripProbe.selectedFolderId, "folder-launch")

            // Quick Switcher open, arrow wrap-around, accept, close
            compare(quickSwitcherProbe.open, false)
            quickSwitcherProbe.show("la")
            compare(quickSwitcherProbe.open, true)
            compare(mockApp.lastSwitcherQuery, "la")
            compare(quickSwitcherProbe.selectedIndex, 0)

            quickSwitcherProbe.moveSelection(1)
            compare(quickSwitcherProbe.selectedIndex, 1)
            quickSwitcherProbe.moveSelection(1)
            compare(quickSwitcherProbe.selectedIndex, 0)

            quickSwitcherProbe.moveSelection(1)
            quickSwitcherProbe.acceptSelection()
            compare(mockApp.activatedSwitcherIndex, 1)
            compare(quickSwitcherProbe.open, false)
        }

        function test_composer_bar_reply_edit_and_send() {
            const strip = findChild(composerProbe, "composerContextStrip")
            const field = findChild(composerProbe, "composerTextArea")
            const cancelBtn = findChild(composerProbe, "composerCancelActionBtn")

            compare(strip.visible, false)

            // Reply state shows strip and cancels via cancel button
            mockApp.replyingToMessageId = "m1"
            mockApp.replyingToSender = "Maya Lin"
            mockApp.replyingToSnippet = "Hello there"
            mockApp.composerActionChanged()
            compare(strip.visible, true)
            waitForRendering(composerProbe)

            mouseClick(cancelBtn)
            compare(strip.visible, false)
            compare(mockApp.replyingToMessageId, "")

            // Edit state populates text and submits cleanly
            mockApp.editingMessageId = "m2"
            mockApp.editingInitialText = "Original message"
            mockApp.composerActionChanged()
            compare(strip.visible, true)
            compare(field.text, "Original message")

            field.text = "Edited message"
            composerProbe.sendCurrent()
            compare(mockApp.lastSubmittedText, "Edited message")
            compare(field.text, "")
            compare(strip.visible, false)
        }
    }
}
