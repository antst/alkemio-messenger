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
        property string sendKeyBehavior: "enter"
        property string activeNavSection: "chats"
        property bool selectedRoomIsGroup: false
        property bool selectedRoomIsAi: false
        property bool selectedRoomIsOnline: true
        property string selectedRoomPresence: "online"
        property bool selectedRoomIsMuted: false
        property bool selectedRoomIsPinned: false
        property bool selectedRoomIsArchived: false
        property string selectedRoomId: "room-maya"
        property string selectedRoomTitle: "Maya Lin"
        property string selectedRoomTopic: "Clarity design"
        property string selectedRoomMonogram: "ML"
        property int selectedRoomColorIndex: 1
        property string selectedRoomPresenceLabel: "Online"
        property var selectedRoomFolderIds: ["folder-launch"]
        property var selectedContactProfile: ({
            handle: "mayalin",
            tagline: "Principal Product Designer",
            description: "Cross-platform Clarity UX",
            locationDisplay: "Amsterdam",
            website: "https://alkem.io/users/mayalin",
            skills: ["Design Systems", "Accessibility"],
            links: []
        })
        property var preferences: ({
            appearance: "system",
            sendKey: "enter",
            notificationsEnabled: true,
            notificationScope: "all",
            playSound: true,
            sound: "default",
            badgeMode: "messages"
        })
        property var myProfile: ({
            displayName: "Alex Mercer",
            handle: "alexmercer",
            tagline: "Desktop Platform Engineer",
            description: "Building Clarity desktop",
            avatarMxcUri: "",
            avatarMonogram: "AM",
            avatarColorIndex: 0
        })
        property bool myProfileLoading: false
        property bool myProfileSaving: false
        property bool myAvatarUploading: false
        property var accountPrivacy: ({
            chatContact: "any_registered",
            allowEmailContact: true,
            profileVisibility: "registered",
            showContributionRolesPublicly: true
        })
        property int sharedMediaCount: 4
        property int sharedFilesCount: 2
        property int sharedLinksCount: 3
        property string sharedContentTab: ""
        property ListModel sharedContent: ListModel {
            property bool loading: false
            property bool hasMore: false
            function mediaLightboxItems() { return [] }
        }
        property string inspectorMode: "info"
        property bool selectedRoomCanStartCall: true
        property bool hasActiveCall: false
        property string callSurfaceMode: "hidden"
        property string callLayoutMode: "grid"
        property int callGridColumns: 2
        property string callRoomId: ""
        property string callRoomTitle: "Product Design & Launch"
        property string callElapsedText: "04:18"
        property bool callMicEnabled: true
        property bool callCameraEnabled: false
        property bool callScreenSharing: false
        property bool hasActiveScreenShare: false
        property string callSharingSourceTitle: ""
        property string callSharingParticipantId: ""
        property string callSharingPresenterName: ""
        property bool activeCallUndocked: false
        property bool callChatVisible: false
        property int callChatUnreadCount: 0
        property ListModel callTimeline: ListModel {
            ListElement { messageId: "cm1"; senderName: "Maya Lin"; senderAvatarMxc: ""; senderAvatarMonogram: "ML"; senderAvatarColorIndex: 1; isSelf: false; timeText: "14:05"; bodyPlain: "Can everyone see the roadmap?"; displayBodyPlain: "Can everyone see the roadmap?"; mediaFilename: ""; mediaFriendlyLabel: ""; isGroupStart: true }
        }
        property int undockCallCount: 0
        property int dockCallCount: 0
        property int focusCallCount: 0
        property int leaveCallCount: 0
        property string lastCallChatMessage: ""
        property bool failNextCallChatSend: false
        signal callChatSendFinished(bool ok)
        function undockCallWindow() { undockCallCount += 1; activeCallUndocked = true; callSurfaceMode = "minimized" }
        function dockCallWindow() { dockCallCount += 1; activeCallUndocked = false; callSurfaceMode = "stage" }
        function focusCallWindow() { focusCallCount += 1 }
        function toggleCallChat() { callChatVisible = !callChatVisible; if (callChatVisible) callChatUnreadCount = 0 }
        function setCallChatVisible(v) { callChatVisible = v; if (callChatVisible) callChatUnreadCount = 0 }
        function sendCallChatMessage(txt) {
            lastCallChatMessage = txt
            if (failNextCallChatSend) {
                failNextCallChatSend = false
                callChatSendFinished(false)
                return
            }
            callTimeline.append({ messageId: "cm-sent", senderName: "You", senderAvatarMxc: "", senderAvatarMonogram: "AM", senderAvatarColorIndex: 0, isSelf: true, timeText: "14:06", bodyPlain: txt, displayBodyPlain: txt, mediaFilename: "", mediaFriendlyLabel: "", isGroupStart: true })
            callChatSendFinished(true)
        }
        property var callParticipants: [
            { id: "local", displayName: "You", avatarMxc: "", avatarMonogram: "AM", avatarColorIndex: 0, isLocal: true, isSpeaking: false, isMuted: false, hasCamera: false, hasScreenShare: false },
            { id: "actor-maya", displayName: "Maya Lin", avatarMxc: "", avatarMonogram: "ML", avatarColorIndex: 1, isLocal: false, isSpeaking: true, isMuted: false, hasCamera: false, hasScreenShare: false }
        ]
        property var screenShareCapabilities: ({ canEnumerateDisplays: true, canEnumerateWindows: true, canCaptureSystemAudio: true, canToggleCursor: true, usesSystemPickerPortal: false })
        property var screenShareSources: []
        property string screenShareError: ""
        property bool hasIncomingCall: false
        property var incomingCall: ({ active: false, callerName: "Sofia Morales", roomTitle: "Sofia Morales", callerMonogram: "SM", callerColorIndex: 4 })
        property var activeThreadRoot: ({ senderName: "Liam Patel", bodyPlain: "clarity-qt-walkthrough.mp4" })
        property ListModel threadReplies: ListModel {
            ListElement { messageId: "t1"; senderName: "Maya Lin"; senderAvatarMxc: ""; senderAvatarMonogram: "ML"; senderAvatarColorIndex: 1; timeText: "13:10"; bodyPlain: "Reply 1"; mediaMxcUri: ""; mediaFriendlyLabel: ""; mediaFilename: ""; mediaKind: ""; mediaPreviewSource: ""; mediaWidth: 0; mediaHeight: 0; mediaSizeBytes: 0; mediaDurationMs: 0; isVoiceNote: false; reactions: [] }
            ListElement { messageId: "t2"; senderName: "Liam Patel"; senderAvatarMxc: ""; senderAvatarMonogram: "LP"; senderAvatarColorIndex: 2; timeText: "13:15"; bodyPlain: "Reply 2"; mediaMxcUri: ""; mediaFriendlyLabel: ""; mediaFilename: ""; mediaKind: ""; mediaPreviewSource: ""; mediaWidth: 0; mediaHeight: 0; mediaSizeBytes: 0; mediaDurationMs: 0; isVoiceNote: false; reactions: [] }
            ListElement { messageId: "t3"; senderName: "Alex Mercer"; senderAvatarMxc: ""; senderAvatarMonogram: "AM"; senderAvatarColorIndex: 0; timeText: "13:20"; bodyPlain: "Reply 3"; mediaMxcUri: ""; mediaFriendlyLabel: ""; mediaFilename: ""; mediaKind: ""; mediaPreviewSource: ""; mediaWidth: 0; mediaHeight: 0; mediaSizeBytes: 0; mediaDurationMs: 0; isVoiceNote: false; reactions: [] }
        }
        property bool isConnected: true
        property var members: [
            { displayName: "Alex Mercer", avatarMonogram: "AM", avatarColorIndex: 0, roleLabel: "Admin", isOnline: true, presence: "online" },
            { displayName: "Maya Lin", avatarMonogram: "ML", avatarColorIndex: 1, roleLabel: "", isOnline: false, presence: "unavailable" }
        ]
        property QtObject notifications: QtObject {
            property string filter: "all"
            property int unreadCount: 1
            property int count: 1
            property bool hasNextPage: false
            property bool loading: false
            property bool loadFailed: false
        }
        property string replyingToMessageId: ""
        property string replyingToSender: ""
        property string replyingToSnippet: ""
        property string editingMessageId: ""
        property string editingInitialText: ""
        property string lastSubmittedText: ""
        property int activatedSwitcherIndex: -1
        property string lastSwitcherQuery: ""
        property var lastReorderedFolderIds: []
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
        function reorderChatFolders(ids) { lastReorderedFolderIds = ids }
        function searchQuickSwitcher(q) { lastSwitcherQuery = q }
        function activateQuickSwitcherIndex(idx) { activatedSwitcherIndex = idx }
        function updatePreference(k, v) {}
        function previewNotificationSound(s) {}
        function setInspectorMode(m) { inspectorMode = m }
        function toggleSelectedRoomMuted() { selectedRoomIsMuted = !selectedRoomIsMuted }
        function toggleSelectedRoomPinned() { selectedRoomIsPinned = !selectedRoomIsPinned }
        function toggleSelectedRoomArchived() { selectedRoomIsArchived = !selectedRoomIsArchived }
        function openExternalUrl(u) {}
        function refreshNotificationsFeed(more) {}
        function markAllNotificationsRead() {}
        function openNotificationItem(id, u) {}
        function refreshMyProfile() {}
        function updateMyProfile(n, t, d) {
            myProfile = {
                displayName: n,
                handle: "alexmercer",
                tagline: t,
                description: d,
                avatarMxcUri: myProfile.avatarMxcUri,
                avatarMonogram: "AM",
                avatarColorIndex: 0
            }
        }
        function pickAndUploadMyAvatar() {}
        function removeMyAvatar() {
            myProfile = {
                displayName: myProfile.displayName,
                handle: "alexmercer",
                tagline: myProfile.tagline,
                description: myProfile.description,
                avatarMxcUri: "",
                avatarMonogram: "AM",
                avatarColorIndex: 0
            }
        }
        function refreshAccountPrivacySettings() {}
        function updateAccountPrivacySetting(k, v) {
            const next = Object.assign({}, accountPrivacy)
            next[k] = v
            accountPrivacy = next
        }
        function openSharedContentTab(t) { sharedContentTab = t }
        function closeSharedContentTab() { sharedContentTab = "" }
        function loadMoreSharedContent() {}
        function openSharedFile(u, f) {}
        function startVoiceCall() {}
        function startVideoCall() {}
        function minimizeCallStage() { callSurfaceMode = "minimized" }
        function expandCallStage() { callSurfaceMode = "stage" }
        function leaveCall() { leaveCallCount += 1; hasActiveCall = false; activeCallUndocked = false; callSurfaceMode = "hidden" }
        function toggleCallMic() { callMicEnabled = !callMicEnabled }
        function toggleCallCamera() { callCameraEnabled = !callCameraEnabled }
        function setCallLayoutMode(m) { callLayoutMode = m }
        function stopScreenShare() { callScreenSharing = false }
        function acceptIncomingCall(v) { hasIncomingCall = false; hasActiveCall = true; callSurfaceMode = "stage" }
        function declineIncomingCall() { hasIncomingCall = false }
        function closeThread() { inspectorMode = "" }
        function sendThreadReply(t) {}
        function toggleReaction(mid, e) {}
        function signOut() {}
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

    ReadByPopover {
        id: readByPopoverProbe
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

    ChatInfoInspector {
        id: inspectorProbe
        width: 320
        height: 540
        visible: false
        appController: mockApp
    }

    SettingsDialog {
        id: settingsProbe
        appController: mockApp
    }

    ProfileEditorDialog {
        id: profileEditorProbe
        appController: mockApp
    }

    ClarityAvatar {
        id: avatarSecurityProbe
        monogram: "ML"
        colorIndex: 1
        size: 40
    }

    CallStage {
        id: callStageProbe
        width: 640
        height: 400
        appController: mockApp
    }

    MinimizedCallCard {
        id: minimizedCallProbe
        width: 280
        appController: mockApp
    }

    IncomingCallCard {
        id: incomingCallProbe
        appController: mockApp
    }

    ThreadInspector {
        id: threadInspectorProbe
        visible: false
        width: 340
        height: 520
        appController: mockApp
    }

    // Sticky-bottom timeline probe matching MessengerShell.qml resize semantics
    ListView {
        id: stickyTimelineProbe
        width: 520
        height: 220
        clip: true
        cacheBuffer: 1200
        footer: Item { width: 1; height: 16 }
        property bool pinnedToBottom: true
        model: 12
        delegate: Item {
            required property int index
            width: ListView.view.width
            implicitHeight: probeTxt.implicitHeight + 16
            height: implicitHeight
            Text {
                id: probeTxt
                width: parent.width - 40
                x: 20
                wrapMode: Text.Wrap
                text: "Message #" + index + " — Long wrapping Clarity message body verifying sticky bottom position across vertical and horizontal window resizes."
            }
        }
        function pinIfSticky() {
            if (pinnedToBottom && count > 0) {
                positionViewAtEnd()
            }
        }
        onHeightChanged: pinIfSticky()
        onWidthChanged: Qt.callLater(pinIfSticky)
        onContentHeightChanged: Qt.callLater(pinIfSticky)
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
            // Short line: toolbar sits cleanly BESIDE text inside the row (zero text overlap!)
            const pBeside = hoverBar.computeToolbarPosition(160, 56, 900, 210, 34, 480)
            verify(pBeside.x >= 480 + 12)
            verify(pBeside.y >= 160)
            verify(pBeside.y <= 160 + 6)

            // Wide 1800 px pane keeps toolbar near reading column (<= 760 px) instead of far right edge
            const pWide = hoverBar.computeToolbarPosition(160, 56, 1800, 210, 34, 520)
            verify(pWide.x >= 520 + 12)
            verify(pWide.x <= 760)

            // Long wrapped line extending under pill X range: lifts cleanly ABOVE the row (zero overlap!)
            const pAbove = hoverBar.computeToolbarPosition(160, 64, 900, 210, 34, 820)
            verify(pAbove.y < 160)

            // Dynamic quickEmojis slice updates live from top_reaction_emojis
            hoverBar.quickEmojis = ["🚀", "👍", "❤️"]
            compare(hoverBar.quickEmojis.length, 3)
            compare(hoverBar.quickEmojis[0], "🚀")

            // requestHide(staleMessageId) NEVER hides newly hovered message (Qt 6 enter-before-leave order)
            hoverBar.targetMessageId = "msg-2"
            hoverBar.active = true
            hoverBar.requestHide("msg-1")
            compare(hoverBar.active, true)
            compare(hoverBar.targetMessageId, "msg-2")
            hoverBar.hideImmediately()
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
            compare(lightbox.clip, true)
            compare(lightbox.currentIndex, 0)
            verify(lightbox.zoomScale < 1.0)

            // Controls stay pinned to window & above mediaFrame from fit through 100%-400% zoom
            const mediaFrame = findChild(lightbox, "lightboxMediaFrame")
            const controlsHud = findChild(lightbox, "lightboxControlsHud")
            const senderHud = findChild(lightbox, "lightboxSenderHud")
            const bottomHud = findChild(lightbox, "lightboxBottomHud")
            verify(mediaFrame !== null && controlsHud !== null && senderHud !== null && bottomHud !== null)
            verify(controlsHud.z > mediaFrame.z)
            verify(senderHud.z > mediaFrame.z)
            verify(bottomHud.z > mediaFrame.z)
            const fitControlsX = controlsHud.x
            const fitControlsY = controlsHud.y
            const fitBottomY = bottomHud.y

            lightbox.toggleFitAndActual()
            compare(lightbox.zoomScale, 1.0)
            compare(controlsHud.x, fitControlsX)
            compare(controlsHud.y, fitControlsY)
            compare(bottomHud.y, fitBottomY)

            lightbox.setZoom(4.0)
            compare(lightbox.zoomScale, 4.0)
            compare(controlsHud.x, fitControlsX)
            compare(controlsHud.y, fitControlsY)
            compare(bottomHud.y, fitBottomY)

            lightbox.toggleFitAndActual()
            verify(lightbox.zoomScale < 1.0)

            lightbox.stepCarousel(1)
            compare(lightbox.currentIndex, 1)
            verify(lightbox.zoomScale <= 1.0)

            // Esc closes Lightbox even when background composer TextArea holds focus (WindowShortcut)
            const composerField = findChild(composerProbe, "composerTextArea")
            verify(composerField !== null)
            composerField.forceActiveFocus()
            waitForRendering(lightbox)
            keyClick(Qt.Key_Escape)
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

        function test_sticky_bottom_timeline_across_vertical_and_horizontal_resize() {
            stickyTimelineProbe.pinnedToBottom = true
            stickyTimelineProbe.positionViewAtEnd()
            waitForRendering(stickyTimelineProbe)
            verify(stickyTimelineProbe.atYEnd)

            // Vertical height resize keeps bottom message glued to bottom
            stickyTimelineProbe.height = 320
            waitForRendering(stickyTimelineProbe)
            verify(stickyTimelineProbe.atYEnd)

            stickyTimelineProbe.height = 180
            waitForRendering(stickyTimelineProbe)
            verify(stickyTimelineProbe.atYEnd)

            // Horizontal width resize (re-wrapping message text & changing contentHeight) stays pinned
            stickyTimelineProbe.width = 280
            wait(20)
            waitForRendering(stickyTimelineProbe)
            verify(stickyTimelineProbe.atYEnd)

            // When user scrolls up (pinnedToBottom = false), resize MUST preserve scroll position
            stickyTimelineProbe.pinnedToBottom = false
            stickyTimelineProbe.contentY = stickyTimelineProbe.originY + 30
            const savedY = stickyTimelineProbe.contentY
            stickyTimelineProbe.height = 240
            waitForRendering(stickyTimelineProbe)
            compare(stickyTimelineProbe.contentY, savedY)
        }

        function test_gap_fill_hydration_keeps_timeline_pinned_and_scroll_state_synced() {
            const shellComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Shell/MessengerShell.qml")
            compare(shellComp.status, Component.Ready)
            const shell = shellComp.createObject(testRoot, {
                width: 960,
                height: 600,
                appController: GapFillHarness.controller
            })
            verify(shell !== null)
            try {
                const lv = findChild(shell, "timelineListView")
                verify(lv !== null)

                // 1. Seed 1 yesterday cached message + 1 today Sliding Sync message (unreadCount == 0)
                GapFillHarness.seedGapState()
                wait(30)
                waitForRendering(lv)
                compare(lv.count, 2)
                compare(lv.pinnedToBottom, true)
                compare(GapFillHarness.controller.timelineAtBottom, true)
                verify(lv.atYEnd)

                // 2. Gap-fill hydration inserts 24 intermediate variable-height messages via TimelineModel::setItems
                //    (beginResetModel/endResetModel). Timeline MUST remain pinned to bottom (never jump to yesterday!).
                GapFillHarness.hydrateGapFill(24)
                wait(40)
                waitForRendering(lv)
                compare(lv.count, 26)
                compare(lv.pinnedToBottom, true)
                compare(GapFillHarness.controller.timelineAtBottom, true)
                verify(lv.atYEnd)
                verify(lv.contentHeight > lv.height)

                // 3. Same-count modelReset (26 -> 26) MUST also remain pinned to bottom via onModelReset
                GapFillHarness.replaceSameCount()
                wait(40)
                waitForRendering(lv)
                compare(lv.count, 26)
                compare(lv.pinnedToBottom, true)
                verify(lv.atYEnd)

                // 4. User scrolls up: timelineAtBottom flips false AND same-room roomsUpdated MUST NOT yank back down
                lv.pinnedToBottom = false
                lv.contentY = lv.originY + 24
                wait(20)
                waitForRendering(lv)
                compare(lv.pinnedToBottom, false)
                compare(GapFillHarness.controller.timelineAtBottom, false)
                verify(!lv.atYEnd)
                const scrolledY = lv.contentY

                GapFillHarness.emitSameRoomRoomsUpdated()
                wait(30)
                waitForRendering(lv)
                compare(lv.pinnedToBottom, false)
                compare(GapFillHarness.controller.timelineAtBottom, false)
                compare(lv.contentY, scrolledY)

                // 5. Switching from scrolled-up Room A to Room B MUST scroll Room B cleanly to bottom!
                const prevRoomId = GapFillHarness.controller.selectedRoomId
                GapFillHarness.selectAlternateHydratedRoom(24)
                verify(GapFillHarness.controller.selectedRoomId !== prevRoomId)
                wait(40)
                waitForRendering(lv)
                compare(lv.count, 26)
                compare(lv.pinnedToBottom, true)
                compare(GapFillHarness.controller.timelineAtBottom, true)
                verify(lv.atYEnd)

                // 6. Scrolling up and back to bottom re-pins and restores timelineAtBottom === true
                lv.pinnedToBottom = false
                lv.contentY = lv.originY + 24
                wait(20)
                compare(GapFillHarness.controller.timelineAtBottom, false)
                lv.scrollToBottom()
                wait(30)
                waitForRendering(lv)
                compare(lv.pinnedToBottom, true)
                compare(GapFillHarness.controller.timelineAtBottom, true)
                verify(lv.atYEnd)
            } finally {
                shell.destroy()
            }
        }

        function test_contact_info_vs_group_info_inspector_and_settings() {
            inspectorProbe.visible = true
            const header = findChild(inspectorProbe, "inspectorHeaderTitle")
            const contactSec = findChild(inspectorProbe, "contactProfileSection")
            const groupSec = findChild(inspectorProbe, "groupMembersSection")
            const leaveBtn = findChild(inspectorProbe, "leaveGroupButton")

            // 1-on-1 Direct -> Contact Info, profile visible, ZERO Members or Leave Group
            mockApp.selectedRoomIsGroup = false
            compare(header.text, ClarityStrings.inspectorContactInfo)
            compare(contactSec.visible, true)
            compare(groupSec.visible, false)
            compare(leaveBtn.visible, false)

            // Group -> Group Info, People (N) & Leave Group visible, no 1-on-1 profile section
            mockApp.selectedRoomIsGroup = true
            compare(header.text, ClarityStrings.inspectorGroupInfo)
            compare(contactSec.visible, false)
            compare(groupSec.visible, true)
            compare(leaveBtn.visible, true)
            mockApp.selectedRoomIsGroup = false
            inspectorProbe.visible = false

            // Settings is a separate non-modal Window opening cleanly to Notifications & Sounds tab
            compare(settingsProbe.modality, Qt.NonModal)
            settingsProbe.openToTab("notifications")
            compare(settingsProbe.opened, true)
            compare(settingsProbe.activeTab, "notifications")
            // Controlled ClarityToggle exposes Accessible.checkable = true
            let foundCheckableToggle = false
            function scanCheckable(item) {
                if (!item) return
                if (item.Accessible && item.Accessible.role === Accessible.CheckBox) {
                    compare(item.Accessible.checkable, true)
                    foundCheckableToggle = true
                }
                const kids = item.children || []
                for (let i = 0; i < kids.length; ++i) scanCheckable(kids[i])
            }
            scanCheckable(settingsProbe.contentItem)
            verify(foundCheckableToggle)
            settingsProbe.close()
            compare(settingsProbe.opened, false)
        }

        function test_slice5_profile_editor_privacy_account_and_shared_content() {
            // 1. Profile Editor opens with hydrated fields and toggles Remove Photo with avatarMxcUri
            profileEditorProbe.openProfileEditor()
            compare(profileEditorProbe.visible, true)
            const nameField = findChild(profileEditorProbe, "profileDisplayNameField")
            const removeBtn = findChild(profileEditorProbe, "removePhotoButton")
            compare(nameField.text, "Alex Mercer")
            compare(removeBtn.visible, false)

            mockApp.myProfile = Object.assign({}, mockApp.myProfile, {
                avatarMxcUri: "mxc://alkem.io/a1"
            })
            compare(removeBtn.visible, true)
            profileEditorProbe.close()
            compare(profileEditorProbe.visible, false)

            // 2. Settings Privacy & Account tab renders profile header card + Alkemio Account Privacy section
            settingsProbe.openToTab("privacy")
            compare(settingsProbe.activeTab, "privacy")
            const profileCard = findChild(settingsProbe.contentItem, "settingsProfileHeaderCard")
            const accountSec = findChild(settingsProbe.contentItem, "accountPrivacySection")
            verify(profileCard !== null && profileCard.visible)
            verify(accountSec !== null && accountSec.visible)
            settingsProbe.close()

            // 3. ChatInfoInspector Shared Content view toggles cleanly from overview pills
            inspectorProbe.visible = true
            const header = findChild(inspectorProbe, "inspectorHeaderTitle")
            const sharedPane = findChild(inspectorProbe, "sharedContentPane")
            compare(sharedPane.visible, false)
            mockApp.openSharedContentTab("media")
            compare(sharedPane.visible, true)
            compare(header.text, ClarityStrings.inspectorShared)
            mockApp.openSharedContentTab("links")
            compare(mockApp.sharedContentTab, "links")
            mockApp.closeSharedContentTab()
            compare(sharedPane.visible, false)
            compare(header.text, ClarityStrings.inspectorContactInfo)
            inspectorProbe.visible = false
        }

        function test_clarity_avatar_mxc_only_security_invariant() {
            // Untrusted remote/local/resource schemes MUST NEVER bypass alkemio-media auth
            const blockedUris = [
                "https://attacker.example/pixel.png",
                "http://evil.example/track.gif",
                "file:///etc/passwd",
                "qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png",
                "image://alkemio-icon/x",
                ""
            ]
            for (let i = 0; i < blockedUris.length; ++i) {
                avatarSecurityProbe.mxcUri = blockedUris[i]
                compare(avatarSecurityProbe.resolvedSource, "")
            }

            // Authenticated mxc:// URIs resolve exclusively through image://alkemio-media/
            avatarSecurityProbe.mxcUri = "mxc://alkem.io/avatar-123"
            compare(avatarSecurityProbe.resolvedSource,
                    "image://alkemio-media/mxc%3A%2F%2Falkem.io%2Favatar-123")

            // Presence dot states: hidden by default, backward-compatible `online: true`,
            // and full tri-state `"online"` (success), `"unavailable"` (warning), `"offline"` (muted).
            const dot = findChild(avatarSecurityProbe, "clarityAvatarPresenceDot")
            verify(dot !== null)
            avatarSecurityProbe.online = false
            avatarSecurityProbe.presence = ""
            compare(dot.visible, false)

            avatarSecurityProbe.online = true
            compare(dot.visible, true)
            compare(dot.color.toString(), ClarityTokens.success.toString())
            compare(dot.Accessible.name, "Online")

            avatarSecurityProbe.online = false
            avatarSecurityProbe.presence = "unavailable"
            compare(dot.visible, true)
            compare(dot.color.toString(), ClarityTokens.warning.toString())
            compare(dot.Accessible.name, "Away")

            avatarSecurityProbe.presence = "offline"
            compare(dot.visible, true)
            verify(dot.color.a > 0.4 && dot.color.a < 0.7)
            compare(dot.Accessible.name, "Offline")

            avatarSecurityProbe.presence = ""
            compare(dot.visible, false)
            compare(dot.Accessible.name, "")
        }

        function test_slice6_calls_stage_minimized_incoming_and_thread_inspector() {
            // 1. Single Call Surface invariant: Hidden -> Stage -> Minimized -> Hidden
            mockApp.callSurfaceMode = "hidden"
            compare(callStageProbe.visible, false)
            compare(minimizedCallProbe.visible, false)

            mockApp.hasActiveCall = true
            mockApp.callSurfaceMode = "stage"
            compare(callStageProbe.visible, true)
            compare(minimizedCallProbe.visible, false)

            // WP-M6a: Live VideoOutput surfaces & Audio/Video Device Switcher exist in CallStage
            const shareVideo = findChild(callStageProbe, "callShareVideoOutput")
            const devicesBtn = findChild(callStageProbe, "callHudDevicesBtn")
            const deviceFlyout = findChild(callStageProbe, "callDeviceFlyout")
            verify(shareVideo !== null)
            verify(devicesBtn !== null)
            verify(deviceFlyout !== null)
            verify(findChild(deviceFlyout, "callDeviceDefaultMicBtn") !== null)
            verify(findChild(deviceFlyout, "callDeviceDefaultSpeakerBtn") !== null)
            verify(findChild(deviceFlyout, "callDeviceDefaultCameraBtn") !== null)

            // Local camera self-view mirrors horizontally (`xScale === -1`); remote tiles & share stage stay un-mirrored
            let localVideos = []
            let remoteVideos = []
            function collectTileVideos(item) {
                if (!item) return
                if (item.objectName === "callTileVideoOutput") {
                    if (item.isLocalTile) localVideos.push(item)
                    else remoteVideos.push(item)
                }
                const kids = item.children || []
                for (let i = 0; i < kids.length; ++i) collectTileVideos(kids[i])
            }
            collectTileVideos(callStageProbe)
            verify(localVideos.length >= 1)
            verify(remoteVideos.length >= 1)
            compare(localVideos[0].transform.length, 1)
            compare(localVideos[0].transform[0].xScale, -1)
            compare(remoteVideos[0].transform.length, 1)
            compare(remoteVideos[0].transform[0].xScale, 1)
            compare(shareVideo.transform.length, 0)

            mockApp.minimizeCallStage()
            compare(callStageProbe.visible, false)
            compare(minimizedCallProbe.visible, true)

            mockApp.leaveCall()
            compare(callStageProbe.visible, false)
            compare(minimizedCallProbe.visible, false)

            // 2. Incoming Call card visibility + Decline
            mockApp.hasIncomingCall = true
            compare(incomingCallProbe.visible, true)
            mockApp.declineIncomingCall()
            compare(incomingCallProbe.visible, false)

            // 3. Rich Thread Inspector header subtitle formatting
            mockApp.selectedRoomTitle = "Product Design & Launch"
            threadInspectorProbe.visible = true
            const title = findChild(threadInspectorProbe, "threadHeaderTitle")
            const sub = findChild(threadInspectorProbe, "threadHeaderSubtitle")
            compare(title.text, ClarityStrings.inspectorThread)
            compare(sub.text, "in Product Design & Launch · 3 replies")
            threadInspectorProbe.visible = false
        }

        function test_calls_grid_share_tile_undock_close_to_dock_and_incall_chat() {
            // 1. Grid layout renders dedicated 16:9 screen share tile for remote presenter
            mockApp.hasActiveCall = true
            mockApp.activeCallUndocked = false
            mockApp.callSurfaceMode = "stage"
            mockApp.callLayoutMode = "grid"
            mockApp.callScreenSharing = false
            mockApp.hasActiveScreenShare = true
            mockApp.callSharingParticipantId = "actor-maya"
            mockApp.callSharingPresenterName = "Maya Lin"
            mockApp.callChatVisible = false
            mockApp.callChatUnreadCount = 3
            mockApp.undockCallCount = 0
            mockApp.dockCallCount = 0
            mockApp.focusCallCount = 0
            mockApp.leaveCallCount = 0
            mockApp.lastCallChatMessage = ""

            const gridShareTile = findChild(callStageProbe, "callGridScreenShareTile")
            const gridShareLabel = findChild(callStageProbe, "callGridShareTileLabel")
            const chatBadge = findChild(callStageProbe, "callChatUnreadBadge")
            const chatBtn = findChild(callStageProbe, "callTopChatBtn")
            const undockBtn = findChild(callStageProbe, "callTopUndockBtn")
            verify(gridShareTile !== null)
            verify(gridShareLabel !== null)
            verify(chatBadge !== null)
            verify(chatBtn !== null)
            verify(undockBtn !== null)

            compare(gridShareTile.visible, true)
            compare(gridShareLabel.text, ClarityStrings.format(ClarityStrings.callsScreenShareTile, { name: "Maya Lin" }))
            compare(chatBadge.visible, true)

            // Clicking top Chat toggle opens chat and clears unread badge
            chatBtn.clicked(null)
            compare(mockApp.callChatVisible, true)
            compare(mockApp.callChatUnreadCount, 0)
            compare(chatBadge.visible, false)

            // 2. Undocking switches MinimizedCallCard to separate-window controls
            undockBtn.clicked(null)
            compare(mockApp.undockCallCount, 1)
            compare(mockApp.activeCallUndocked, true)
            compare(minimizedCallProbe.visible, true)
            const focusBtn = findChild(minimizedCallProbe, "minimizedCallFocusBtn")
            const dockBtn = findChild(minimizedCallProbe, "minimizedCallDockBtn")
            const minSub = findChild(minimizedCallProbe, "minimizedCallSubtitle")
            verify(focusBtn !== null && dockBtn !== null && minSub !== null)
            verify(minSub.text.indexOf(ClarityStrings.callsInSeparateWindow) >= 0)
            focusBtn.clicked()
            compare(mockApp.focusCallCount, 1)

            // 3. CallWindow OS close button cleanly docks back WITHOUT hanging up, and hosts Col 2 InCallChatPane
            const callWinComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Calls/CallWindow.qml")
            compare(callWinComp.status, Component.Ready)
            const callWin = callWinComp.createObject(testRoot, { appController: mockApp })
            verify(callWin !== null)
            try {
                const undockedChat = findChild(callWin.contentItem, "undockedInCallChatPane")
                const chatInput = findChild(callWin.contentItem, "inCallChatInput")
                const chatSendBtn = findChild(callWin.contentItem, "inCallChatSendBtn")
                verify(undockedChat !== null && chatInput !== null && chatSendBtn !== null)
                compare(undockedChat.visible, true)

                // Opus D7: failed send MUST preserve typed composer text!
                mockApp.failNextCallChatSend = true
                chatInput.text = "Keep me on network error"
                chatSendBtn.clicked()
                compare(chatInput.text, "Keep me on network error")

                // Successful send clears composer cleanly
                chatInput.text = "Hello from undocked Col 2 chat"
                chatSendBtn.clicked()
                compare(mockApp.lastCallChatMessage, "Hello from undocked Col 2 chat")
                compare(chatInput.text, "")

                // Rich text code block renderer strips raw ``` fences cleanly
                const parsed = undockedChat.parseBodyBlocks("Check snippet:\n```qml\ncolor: surfaceOwn\n```")
                compare(parsed.length, 2)
                compare(parsed[0].kind, "text")
                compare(parsed[1].kind, "code")
                compare(parsed[1].text, "color: surfaceOwn")

                // OS close intercepts and calls dockCallWindow() instead of leaveCall()
                const dockBefore = mockApp.dockCallCount
                callWin.close()
                compare(mockApp.dockCallCount, dockBefore + 1)
                compare(mockApp.activeCallUndocked, false)
                compare(mockApp.hasActiveCall, true)
                compare(mockApp.leaveCallCount, 0)
            } finally {
                callWin.explicitQuitRequested = true
                callWin.destroy()
            }

            // Reset shared mockApp call fields
            mockApp.hasActiveScreenShare = false
            mockApp.callSharingParticipantId = ""
            mockApp.callSharingPresenterName = ""
            mockApp.callChatVisible = false
            mockApp.callChatUnreadCount = 0
            mockApp.leaveCall()
        }

        function test_calls_r3_plaintext_security_composer_ownership_and_software_frame_timer() {
            // 1. PlainText security on InCallChatPane (code blocks, attachments, sender names, room titles)
            const secCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string authState: "signed_in"
                    property string callRoomId: "room-sec"
                    property string callRoomTitle: "<img src='https://evil.example/title.png'> Launch"
                    property bool deferSend: true
                    property int sendCalls: 0
                    property ListModel callTimeline: ListModel {
                        ListElement {
                            messageId: "m-code"
                            senderName: "<img src='https://evil.example/sender.png'> Maya"
                            senderAvatarMxc: ""
                            senderAvatarMonogram: "ML"
                            senderAvatarColorIndex: 1
                            isSelf: false
                            timeText: "14:10"
                            bodyPlain: "\`\`\`html\\n<img src=\\"https://evil.example/pixel.png\\">\\n\`\`\`"
                            displayBodyPlain: "\`\`\`html\\n<img src=\\"https://evil.example/pixel.png\\">\\n\`\`\`"
                            mediaFilename: ""
                            mediaFriendlyLabel: ""
                            isGroupStart: true
                        }
                        ListElement {
                            messageId: "m-att"
                            senderName: "Liam Patel"
                            senderAvatarMxc: ""
                            senderAvatarMonogram: "LP"
                            senderAvatarColorIndex: 2
                            isSelf: true
                            timeText: "14:11"
                            bodyPlain: ""
                            displayBodyPlain: ""
                            mediaFilename: "<img src='https://evil.example/file.png'>.pdf"
                            mediaFriendlyLabel: "Document"
                            isGroupStart: true
                        }
                    }
                    signal callChatSendFinished(bool ok)
                    function setCallChatVisible(v) {}
                    function sendCallChatMessage(txt) {
                        sendCalls += 1
                        if (!deferSend) {
                            callChatSendFinished(true)
                        }
                    }
                }
            `, testRoot)
            verify(secCtrl !== null)

            const paneComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Calls/InCallChatPane.qml")
            compare(paneComp.status, Component.Ready)
            const paneA = paneComp.createObject(testRoot, { appController: secCtrl, width: 320, height: 420 })
            const paneB = paneComp.createObject(testRoot, { appController: secCtrl, width: 320, height: 420, isUndocked: true })
            verify(paneA !== null && paneB !== null)

            try {
                waitForRendering(paneA)
                tryVerify(() => findChild(paneA, "inCallChatCodeText") !== null, 1000)

                const roomTitleTxt = findChild(paneA, "inCallChatRoomTitle")
                const senderTxt = findChild(paneA, "inCallChatSenderName")
                const codeTxt = findChild(paneA, "inCallChatCodeText")
                const attTxt = findChild(paneA, "inCallChatAttachmentText")
                verify(roomTitleTxt !== null && senderTxt !== null && codeTxt !== null && attTxt !== null)

                compare(roomTitleTxt.textFormat, Text.PlainText)
                compare(senderTxt.textFormat, Text.PlainText)
                compare(codeTxt.textFormat, Text.PlainText)
                compare(attTxt.textFormat, Text.PlainText)

                // 2a. Pane-local ownership: sending from paneA never wipes paneB's draft
                const inputA = findChild(paneA, "inCallChatInput")
                const sendBtnA = findChild(paneA, "inCallChatSendBtn")
                const composerA = findChild(paneA, "inCallChatComposerRow")
                const inputB = findChild(paneB, "inCallChatInput")
                const composerB = findChild(paneB, "inCallChatComposerRow")
                verify(inputA !== null && sendBtnA !== null && composerA !== null && inputB !== null && composerB !== null)

                inputA.text = "Docked message"
                inputB.text = "Undocked draft"
                sendBtnA.clicked()
                compare(composerA.pendingSend, true)
                compare(composerB.pendingSend, false)
                compare(sendBtnA.enabled, false)

                secCtrl.callChatSendFinished(true)
                compare(composerA.pendingSend, false)
                compare(inputA.text, "")
                compare(inputB.text, "Undocked draft")

                // 2b. Editing inputA while send is in-flight preserves the newer user text on ok
                inputA.text = "Initial"
                sendBtnA.clicked()
                compare(composerA.pendingSend, true)
                inputA.text = "Initial + kept typing"
                secCtrl.callChatSendFinished(true)
                compare(composerA.pendingSend, false)
                compare(inputA.text, "Initial + kept typing")

                // 2c. Room change unlocks stale pendingSend
                sendBtnA.clicked()
                compare(composerA.pendingSend, true)
                compare(sendBtnA.enabled, false)
                secCtrl.callRoomId = "room-other"
                compare(composerA.pendingSend, false)
                compare(sendBtnA.enabled, true)

                // 2d. Auth state change unlocks stale pendingSend
                sendBtnA.clicked()
                compare(composerA.pendingSend, true)
                compare(sendBtnA.enabled, false)
                secCtrl.authState = "signed_out"
                compare(composerA.pendingSend, false)
                compare(sendBtnA.enabled, true)
            } finally {
                paneA.destroy()
                paneB.destroy()
                secCtrl.destroy()
            }

            // 3. Software-renderer live frame refresh timer ticks while active and stops when hidden
            const swCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool hasActiveCall: true
                    property bool activeCallUndocked: false
                    property string callSurfaceMode: "stage"
                    property string callLayoutMode: "share_focus"
                    property int callGridColumns: 2
                    property string callRoomTitle: "QA Share"
                    property string callElapsedText: "01:00"
                    property bool callMicEnabled: true
                    property bool callCameraEnabled: false
                    property bool callScreenSharing: false
                    property bool hasActiveScreenShare: true
                    property string callSharingSourceTitle: "Deck"
                    property string callSharingParticipantId: "actor-maya"
                    property string callSharingPresenterName: "Maya Lin"
                    property bool callChatVisible: false
                    property int callChatUnreadCount: 0
                    property var callParticipants: [
                        { id: "local", displayName: "You", avatarMxc: "", avatarMonogram: "AM", avatarColorIndex: 0, isLocal: true, isSpeaking: false, isMuted: false, hasCamera: false, hasScreenShare: false },
                        { id: "actor-maya", displayName: "Maya Lin", avatarMxc: "", avatarMonogram: "ML", avatarColorIndex: 1, isLocal: false, isSpeaking: true, isMuted: false, hasCamera: false, hasScreenShare: true }
                    ]
                    property QtObject callVideoHub: QtObject {
                        signal activeStreamsChanged()
                        function hasActiveFrame(pid, isScreen) { return isScreen && pid === "actor-maya" }
                        function attachSink(pid, isScreen, sink) {}
                        function detachSink(pid, isScreen, sink) {}
                    }
                    property var mediaDevices: null
                }
            `, testRoot)
            verify(swCtrl !== null)

            const stageComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Calls/CallStage.qml")
            compare(stageComp.status, Component.Ready)
            const swStage = stageComp.createObject(testRoot, {
                appController: swCtrl,
                width: 640,
                height: 360,
                forceSoftwareFrameFallback: true
            })
            verify(swStage !== null)

            try {
                waitForRendering(swStage)
                const sfImg = findChild(swStage, "callShareFocusSoftwareImage")
                const sfTimer = findChild(swStage, "callShareFocusSoftwareTimer")
                const gridImg = findChild(swStage, "callGridShareSoftwareImage")
                const gridTimer = findChild(swStage, "callGridShareSoftwareTimer")
                verify(sfImg !== null && sfTimer !== null && gridImg !== null && gridTimer !== null)

                // Active in share_focus -> Share Focus timer runs & advances tick + URL, Grid timer stays stopped
                compare(sfImg.visible, true)
                compare(sfTimer.running, true)
                compare(gridTimer.running, false)
                tryVerify(() => sfImg.softwareFrameTick >= 2, 1000)
                verify(sfImg.source.toString().indexOf("&t=" + sfImg.softwareFrameTick) >= 0)

                // Switch to grid -> Share Focus timer stops, Grid timer runs & ticks
                swCtrl.callLayoutMode = "grid"
                compare(sfTimer.running, false)
                const sfFrozenTick = sfImg.softwareFrameTick
                compare(gridImg.visible, true)
                compare(gridTimer.running, true)
                tryVerify(() => gridImg.softwareFrameTick >= 2, 1000)
                verify(gridImg.source.toString().indexOf("&t=" + gridImg.softwareFrameTick) >= 0)

                // Hide stage -> both timers stop and ticks remain frozen
                swCtrl.callSurfaceMode = "minimized"
                compare(gridTimer.running, false)
                compare(sfTimer.running, false)
                const gridFrozenTick = gridImg.softwareFrameTick
                wait(180)
                compare(sfImg.softwareFrameTick, sfFrozenTick)
                compare(gridImg.softwareFrameTick, gridFrozenTick)
            } finally {
                swStage.destroy()
                swCtrl.destroy()
            }
        }

        function test_read_by_popover_and_folder_reorder() {
            // 1. ReadByPopover renders header count, 3 reader rows without scroll, and empty state
            readByPopoverProbe.openForReaders(a11yBtn, "msg-core-5", [
                { actorId: "a1", displayName: "Maya Lin", avatarMxc: "", avatarMonogram: "ML", avatarColorIndex: 1, timeText: "14:25" },
                { actorId: "a2", displayName: "Liam Patel", avatarMxc: "", avatarMonogram: "LP", avatarColorIndex: 2, timeText: "14:22" },
                { actorId: "a3", displayName: "Noah Kim", avatarMxc: "", avatarMonogram: "NK", avatarColorIndex: 4, timeText: "14:20" }
            ])
            compare(readByPopoverProbe.visible, true)
            const hdr = findChild(readByPopoverProbe, "readByHeaderTitle")
            const list = findChild(readByPopoverProbe, "readByListView")
            compare(hdr.text, ClarityStrings.format(ClarityStrings.timelineReadByTitle, { count: 3 }))
            compare(list.count, 3)
            compare(list.interactive, false)

            readByPopoverProbe.openForReaders(a11yBtn, "msg-empty", [])
            const emptyLbl = findChild(readByPopoverProbe, "readByEmptyLabel")
            compare(emptyLbl.visible, true)
            compare(emptyLbl.text, ClarityStrings.timelineReadByEmpty)
            readByPopoverProbe.close()

            // 2. FolderStrip drag reorder moves custom folder ahead of built-in "All"
            folderStripProbe.commitFolderDragReorder(2, 0)
            compare(mockApp.lastReorderedFolderIds.length, 3)
            compare(mockApp.lastReorderedFolderIds[0], "folder-launch")
            compare(mockApp.lastReorderedFolderIds[1], "all")
            compare(mockApp.lastReorderedFolderIds[2], "unread")

            // 3. Mouse-wheel vertical delta scrolls FolderStrip horizontally & clamps cleanly
            const savedW = folderStripProbe.width
            folderStripProbe.width = 90
            waitForRendering(folderStripProbe)
            const flick = findChild(folderStripProbe, "folderStripFlickable")
            verify(flick !== null)
            flick.contentX = 0
            compare(flick.contentX, 0)
            folderStripProbe.scrollByWheelDelta(0, -120)
            verify(flick.contentX > 0)
            folderStripProbe.scrollByWheelDelta(0, 1200)
            compare(flick.contentX, 0)
            folderStripProbe.width = savedW
        }

        function test_surface_own_and_4_8_16_timeline_rhythm_tokens() {
            const savedDark = ClarityTokens.dark
            const savedHc = ClarityTokens.highContrast

            // 4-8-16 rhythm & own-turn panel tokens
            compare(ClarityTokens.layout_timelineParagraphGap, 4)
            compare(ClarityTokens.layout_timelineBurstGapDesktop, 8)
            compare(ClarityTokens.layout_timelineTurnGapDesktop, 16)
            compare(ClarityTokens.layout_timelineOwnPanelPaddingDesktop, 8)
            compare(ClarityTokens.layout_timelineOwnPanelBleed, 8)

            // Opaque surfaceOwn across all 4 themes
            ClarityTokens.dark = false
            ClarityTokens.highContrast = false
            compare(ClarityTokens.surfaceOwn.toString(), "#f6f9fa")
            compare(ClarityTokens.surfaceOwn.a, 1.0)

            ClarityTokens.dark = true
            ClarityTokens.highContrast = false
            compare(ClarityTokens.surfaceOwn.toString(), "#1f2327")
            compare(ClarityTokens.surfaceOwn.a, 1.0)

            ClarityTokens.dark = false
            ClarityTokens.highContrast = true
            compare(ClarityTokens.surfaceOwn.toString(), "#f1f6f7")

            ClarityTokens.dark = true
            ClarityTokens.highContrast = true
            compare(ClarityTokens.surfaceOwn.toString(), "#191d21")

            ClarityTokens.dark = savedDark
            ClarityTokens.highContrast = savedHc
        }

        function test_memo_commands_scope_isolation_and_doc_tokens() {
            // Memo-scoped commands exist alongside app-scoped commands without collision
            compare(ClarityCommands.chord_quickSwitcher, "Ctrl+K")
            compare(ClarityCommands.chord_memoLink, "Ctrl+K")
            compare(ClarityCommands.chord_toggleCamera, "Ctrl+E")
            compare(ClarityCommands.chord_memoInlineCode, "Ctrl+E")
            compare(ClarityCommands.chord_memoFind, "Ctrl+F")

            let foundAppK = false
            let foundMemoK = false
            for (let i = 0; i < ClarityCommands.all.length; ++i) {
                const c = ClarityCommands.all[i]
                if (c.id === "quick_switcher" && c.scope === "app") foundAppK = true
                if (c.id === "memo_link" && c.scope === "memo") foundMemoK = true
            }
            verify(foundAppK)
            verify(foundMemoK)

            // New doc typography & icon tokens generated cleanly
            compare(ClarityTokens.fontSize_docBody, 15)
            compare(ClarityTokens.fontSize_docH1, 24)
            compare(ClarityTokens.layout_docBannerHeight, 36)
            compare(ClarityIcons.docMemo, "qrc:/Alkemio/icons/lucide/file-text.svg")
            compare(ClarityIcons.docWhiteboard, "qrc:/Alkemio/icons/lucide/presentation.svg")
            compare(ClarityStrings.feedOpenMemo, "Open Memo")
            compare(ClarityStrings.feedOpenWhiteboard, "Open Whiteboard")
        }

        function test_memo_table_cell_back_to_back_edits_do_not_duplicate_chars() {
            const mockCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string title: "Cell Test"
                    property bool editable: true
                    property int revision: 1
                    property bool canUndo: false
                    property bool canRedo: false
                    property string findQuery: ""
                    property int findMatchCount: 0
                    property int findCurrentIndex: -1
                    property var collaborators: []
                    property var segmentLayout: [{ kind: "table", colCount: 1, cellCount: 1 }]
                    property string cellText: "Ready"
                    property var cellTarget: null
                    property var editLog: []
                    property int remappedCaret: -1
                    signal snapshotChanged()
                    function flowTextForSegment(seg, cell) { return cellText }
                    function tableCellHeader(seg, cell) { return false }
                    function decoratedBlocksForSegment(seg) { return [] }
                    function applyFlowToTextDocument(doc, seg, dark) {}
                    function readRawFlowText(_doc) { return cellTarget ? cellTarget.text : cellText }
                    function remapUtf16Offset(oldT, newT, pos) { return Math.min(pos, newT.length) }
                    function lastRemappedCaret() { return remappedCaret }
                    function applyTextEdit(seg, cell, lo, hi, inserted) {
                        editLog.push({ lo: lo, hi: hi, text: inserted })
                        cellText = cellText.slice(0, lo) + inserted + cellText.slice(hi)
                        remappedCaret = lo + inserted.length
                        revision += 1
                        snapshotChanged()
                        return true
                    }
                }
            `, testRoot)
            const view = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.App
                MemoEditorView { width: 640; height: 400 }
            `, testRoot)
            try {
                view.docController = mockCtrl
                waitForRendering(view)
                const cellEdit = findChild(view, "memoTableCellEdit_0_0")
                verify(cellEdit !== null)
                mockCtrl.cellTarget = cellEdit
                compare(cellEdit.text, "Ready")

                // Focus cell and perform two back-to-back keystrokes before any external DocumentChanged:
                // baseline MUST advance after keystroke 1 so keystroke 2 sends (6, 6, "?"), not (5, 5, "!?")!
                if (testRoot.Window.window) {
                    testRoot.Window.window.requestActivate()
                }
                mouseClick(cellEdit)
                cellEdit.forceActiveFocus()
                tryVerify(function() { return cellEdit.activeFocus }, 500)
                cellEdit.cursorPosition = cellEdit.length
                cellEdit.insert(5, "!")
                cellEdit.insert(6, "?")

                compare(mockCtrl.cellText, "Ready!?")
                compare(mockCtrl.editLog.length, 2)
                compare(mockCtrl.editLog[0].lo, 5)
                compare(mockCtrl.editLog[0].hi, 5)
                compare(mockCtrl.editLog[0].text, "!")
                compare(mockCtrl.editLog[1].lo, 6)
                compare(mockCtrl.editLog[1].hi, 6)
                compare(mockCtrl.editLog[1].text, "?")
            } finally {
                view.destroy()
                mockCtrl.destroy()
            }
        }

        function findMenuItemByName(rootObj, menuName, itemName) {
            const menu = findChild(rootObj, menuName)
            if (!menu) return null
            const cnt = menu.count !== undefined ? menu.count : 0
            for (let i = 0; i < cnt; ++i) {
                const it = menu.itemAt(i)
                if (it && it.objectName === itemName) return it
            }
            return null
        }

        function test_activity_master_detail_pane_and_filters() {
            const mockActivity = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string selectedNotificationId: ""
                    property var selectedNotification: ({})
                    property int openCount: 0
                    property bool lastForceBrowser: false
                    property int toggleReadCount: 0
                    property string lastCopiedUrl: ""
                    property int markAllReadCount: 0
                    property ListModel notifications: ListModel {
                        property string filter: "all"
                        property int unreadCount: 3
                        property bool hasNextPage: false
                        property bool loading: false
                        property bool loadFailed: false
                        ListElement {
                            notificationId: "notif-1"
                            category: "Memo"
                            title: "Maya Lin · Climate Lab Policy Sprint"
                            body: "Can we include the 2026 desktop accessibility benchmarks?"
                            actorName: "Maya Lin"
                            actorAvatarMxc: ""
                            actorAvatarMonogram: "ML"
                            actorAvatarColorIndex: 1
                            isRead: false
                            timestampText: "8m ago"
                            browserUrl: "https://alkem.io/climate-lab/collaboration/policy-sprint"
                            hasDocumentTarget: true
                            documentId: "doc-memo-policy"
                            documentKind: "memo"
                            documentTitle: "Climate Lab Policy Sprint"
                            documentUrl: "https://alkem.io/climate-lab/collaboration/policy-sprint"
                        }
                    }
                    function selectNotification(id) { selectedNotificationId = id }
                    property bool experimentalSpacesEnabled: true
                    function openSelectedNotification(forceBrowser) { openCount += 1; lastForceBrowser = forceBrowser }
                    function toggleSelectedNotificationRead() { toggleReadCount += 1 }
                    function copyNotificationLink(url) { lastCopiedUrl = url }
                    function markAllNotificationsRead() { markAllReadCount += 1 }
                    function refreshNotificationsFeed(more) {}
                    function notificationTargetType(id) { return "memo" }
                }
            `, testRoot)

            const sidebar = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.App
                NotificationsFeedPane { width: 300; height: 600 }
            `, testRoot)
            const detail = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.App
                ActivityDetailPane { width: 760; height: 600 }
            `, testRoot)

            try {
                sidebar.appController = mockActivity
                detail.appController = mockActivity
                waitForRendering(sidebar)
                waitForRendering(detail)

                // 1. WP-M7-1e Calm Activity Header: filter lives in `⋯` overflow menu; active filter shows removable chip!
                verify(findChild(sidebar, "feedFilterAll") === null)
                verify(findChild(sidebar, "feedRefreshBtn") === null)
                const menuMentions = findMenuItemByName(sidebar, "activityOverflowMenu", "activityMenuFilterMentions")
                const menuInvites = findMenuItemByName(sidebar, "activityOverflowMenu", "activityMenuFilterInvitations")
                const menuAll = findMenuItemByName(sidebar, "activityOverflowMenu", "activityMenuFilterAll")
                const menuMarkAll = findMenuItemByName(sidebar, "activityOverflowMenu", "activityMenuMarkAllRead")
                verify(menuMentions !== null && menuInvites !== null && menuAll !== null && menuMarkAll !== null)
                menuMentions.triggered()
                compare(mockActivity.notifications.filter, "mentions")
                const activeFilterChip = findChild(sidebar, "activityActiveFilterChip")
                verify(activeFilterChip !== null && activeFilterChip.visible)
                menuInvites.triggered()
                compare(mockActivity.notifications.filter, "invitations")
                menuAll.triggered()
                compare(mockActivity.notifications.filter, "all")
                menuMarkAll.triggered()
                compare(mockActivity.markAllReadCount, 1)

                // 2. Empty Column 3 canvas renders calm Select a notification + unread count
                const emptyBox = findChild(detail, "activityDetailEmptyState")
                const emptyTitle = findChild(detail, "activityEmptyTitle")
                const emptyUnread = findChild(detail, "activityEmptyUnreadCount")
                verify(emptyBox !== null && emptyBox.visible)
                compare(emptyTitle.text, ClarityStrings.feedSelectTitle)
                compare(emptyUnread.text, "3 unread notifications")

                // 3. Memo detail card: Open Memo (primary) + `⋯` menu (`Open in browser ↗`, Copy link, Mark read)
                mockActivity.selectedNotificationId = "notif-1"
                mockActivity.selectedNotification = {
                    notificationId: "notif-1",
                    category: "Memo",
                    kind: "mention",
                    title: "Maya Lin · Climate Lab Policy Sprint",
                    body: "Can we include the 2026 desktop accessibility benchmarks?",
                    actorName: "Maya Lin",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "ML",
                    actorAvatarColorIndex: 1,
                    isRead: false,
                    timestampText: "8m ago",
                    fullTimestampText: "Today · 14:25",
                    effectiveUrl: "https://alkem.io/climate-lab/collaboration/policy-sprint",
                    targetType: "memo",
                    targetSpaceId: "space-coastal",
                    targetSpaceName: "Coastal Resilience",
                    isInvitation: false,
                    isMention: true,
                    isSpaceUpdate: false
                }
                const primaryBtn = findChild(detail, "activityDetailPrimaryBtn")
                const browserMenuItem = findMenuItemByName(detail, "activityDetailOverflowMenu", "activityDetailBrowserMenuItem")
                const copyMenuItem = findMenuItemByName(detail, "activityDetailOverflowMenu", "activityDetailCopyLinkMenuItem")
                const toggleMenuItem = findMenuItemByName(detail, "activityDetailOverflowMenu", "activityDetailToggleReadMenuItem")
                const openSpaceBtn = findChild(detail, "activityDetailOpenSpaceBtn")
                const kindBadge = findChild(detail, "activityDetailKindBadge")
                compare(emptyBox.visible, false)
                compare(kindBadge.text, ClarityStrings.feedKindMemo)
                compare(primaryBtn.visible, true)
                compare(primaryBtn.text, ClarityStrings.feedOpenMemo)
                compare(openSpaceBtn.visible, true)
                compare(openSpaceBtn.variant, "secondary")
                compare(openSpaceBtn.text, "Open in Coastal Resilience")
                verify(browserMenuItem !== null && copyMenuItem !== null && toggleMenuItem !== null)
                compare(toggleMenuItem.text, ClarityStrings.feedMarkRead)

                primaryBtn.clicked()
                compare(mockActivity.openCount, 1)
                compare(mockActivity.lastForceBrowser, false)
                browserMenuItem.triggered()
                compare(mockActivity.openCount, 2)
                compare(mockActivity.lastForceBrowser, true)
                copyMenuItem.triggered()
                compare(mockActivity.lastCopiedUrl, "https://alkem.io/climate-lab/collaboration/policy-sprint")
                toggleMenuItem.triggered()
                compare(mockActivity.toggleReadCount, 1)

                // 4. Space update detail card: no item action -> `Open in <Space>` is filled primary, browser in `⋯`!
                mockActivity.selectedNotificationId = "notif-4"
                mockActivity.selectedNotification = {
                    notificationId: "notif-4",
                    category: "Space",
                    kind: "SPACE_POST",
                    title: "Alkemio Clarity Design System milestone reached",
                    body: "Cross-platform design tokens passed.",
                    actorName: "Noah Kim",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "NK",
                    actorAvatarColorIndex: 3,
                    isRead: true,
                    timestampText: "Yesterday",
                    fullTimestampText: "Yesterday · 11:00",
                    effectiveUrl: "https://alkem.io/alkemio/updates/clarity-milestone",
                    targetType: "browser",
                    isInvitation: false,
                    isMention: false,
                    isSpaceUpdate: true
                }
                const actorNameTxt = findChild(detail, "activityDetailActorName")
                const acceptBtn = findChild(detail, "activityDetailAcceptInviteBtn")
                verify(actorNameTxt !== null && openSpaceBtn !== null && acceptBtn !== null)
                compare(actorNameTxt.textFormat, Text.PlainText)
                compare(kindBadge.text, ClarityStrings.feedKindSpace)
                compare(primaryBtn.visible, false)
                verify(findChild(detail, "activityDetailContextHint") === null)
                compare(openSpaceBtn.visible, false)
                compare(toggleMenuItem.text, ClarityStrings.feedMarkUnread)

                // 4b. Space update WITH targetSpaceId shows filled `Open in Space` fallback when name unknown
                mockActivity.selectedNotification = {
                    notificationId: "notif-4",
                    category: "Space",
                    kind: "SPACE_POST",
                    title: "Pilot location proposals published",
                    body: "3 responses submitted.",
                    actorName: "Noah Kim",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "NK",
                    actorAvatarColorIndex: 3,
                    isRead: true,
                    timestampText: "Yesterday",
                    fullTimestampText: "Yesterday · 11:00",
                    effectiveUrl: "https://alkem.io/coastal/posts/pilot-location-proposals",
                    targetType: "browser",
                    targetSpaceId: "space-coastal",
                    targetPostId: "post-coastal-callout",
                    hasDocumentTarget: false,
                    hasInvitationAction: false,
                    isInvitation: false,
                    isMention: false,
                    isSpaceUpdate: true
                }
                compare(openSpaceBtn.visible, true)
                compare(openSpaceBtn.variant, "primary")
                compare(openSpaceBtn.text, ClarityStrings.spacesOpenInSpace)

                // 4c. WP-M7-1c DRY: Invitation Accept/Decline driven strictly by authoritative `hasInvitationAction`!
                mockActivity.selectedNotificationId = "notif-inv-read"
                mockActivity.selectedNotification = {
                    notificationId: "notif-inv-read",
                    category: "Invitation",
                    kind: "invitation_received",
                    title: "Reviewer invitation",
                    body: "Join Harbor Pilot",
                    actorName: "Maya Lin",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "ML",
                    actorAvatarColorIndex: 1,
                    isRead: true,
                    timestampText: "14h ago",
                    fullTimestampText: "Yesterday · 19:00",
                    effectiveUrl: "https://alkem.io/coastal/harbor-pilot/invitations",
                    targetType: "browser",
                    targetSpaceId: "space-coastal-harbor",
                    targetRequestId: "req-harbor-still-open",
                    hasInvitationAction: true,
                    invitationRequestId: "req-harbor-still-open",
                    invitationSpaceId: "space-coastal-harbor",
                    invitationAcceptEvent: "ACCEPT",
                    invitationRejectEvent: "REJECT",
                    isInvitation: true,
                    isMention: false,
                    isSpaceUpdate: false
                }
                compare(acceptBtn.visible, true)

                mockActivity.selectedNotificationId = "notif-org-welcome"
                mockActivity.selectedNotification = {
                    notificationId: "notif-org-welcome",
                    category: "Space",
                    kind: "organization_invited_to_space",
                    title: "Welcome to Coastal Lab",
                    body: "Already accepted.",
                    actorName: "Alkemio",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "AL",
                    actorAvatarColorIndex: 0,
                    isRead: false,
                    timestampText: "5m ago",
                    fullTimestampText: "Today · 14:25",
                    effectiveUrl: "https://alkem.io/coastal",
                    targetType: "browser",
                    targetSpaceId: "space-coastal",
                    targetRequestId: "req-already-accepted",
                    hasInvitationAction: false,
                    isInvitation: false,
                    isMention: false,
                    isSpaceUpdate: true
                }
                compare(acceptBtn.visible, false)

                // 4d. WP-M7-1c: Native PDF Activity card shows "PDF" badge + "Open PDF" primary CTA + "Open in Browser" secondary!
                mockActivity.selectedNotificationId = "notif-pdf-brief"
                mockActivity.selectedNotification = {
                    notificationId: "notif-pdf-brief",
                    category: "Document",
                    kind: "post_published",
                    title: "Coastal Adaptation Grant Brief.pdf",
                    body: "Uploaded final matching brief.",
                    actorName: "Sofia Morales",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "SM",
                    actorAvatarColorIndex: 4,
                    isRead: false,
                    timestampText: "20m ago",
                    fullTimestampText: "Today · 14:10",
                    effectiveUrl: "https://alkem.io/coastal/documents/doc-pdf-brief",
                    targetType: "pdf",
                    hasDocumentTarget: true,
                    hasInvitationAction: false,
                    isInvitation: false,
                    isMention: false,
                    isSpaceUpdate: false
                }
                compare(kindBadge.text, ClarityStrings.pdfKindLabel)
                compare(primaryBtn.text, ClarityStrings.pdfOpenDocument)
                const detailOverflow = findChild(detail, "activityDetailOverflowMenu")
                verify(detailOverflow !== null)
                detailOverflow.open()
                compare(browserMenuItem.visible, true)
                compare(copyMenuItem.visible, true)
                detailOverflow.close()

                // 5. Chat notification target shows Open Chat primary CTA
                mockActivity.selectedNotificationId = "notif-chat"
                mockActivity.selectedNotification = {
                    notificationId: "notif-chat",
                    category: "Mention",
                    kind: "mention",
                    title: "Maya mentioned you in Core Team",
                    body: "Please check the release checklist.",
                    actorName: "Maya Lin",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "ML",
                    actorAvatarColorIndex: 1,
                    isRead: false,
                    timestampText: "2m ago",
                    fullTimestampText: "Today · 14:30",
                    effectiveUrl: "https://alkem.io/chat/room-core-team",
                    targetType: "chat",
                    isInvitation: false,
                    isMention: true,
                    isSpaceUpdate: false
                }
                compare(primaryBtn.text, ClarityStrings.feedOpenChat)

                // 6. Invalid URL scheme hides Copy link & Open in Browser in `⋯` menu!
                mockActivity.selectedNotificationId = "notif-bad-url"
                mockActivity.selectedNotification = {
                    notificationId: "notif-bad-url",
                    category: "Memo",
                    kind: "mention",
                    title: "Untrusted scheme test",
                    body: "Should hide browser & copy link buttons.",
                    actorName: "Maya Lin",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "ML",
                    actorAvatarColorIndex: 1,
                    isRead: false,
                    timestampText: "1m ago",
                    fullTimestampText: "Today · 14:31",
                    effectiveUrl: "javascript:alert(1)",
                    targetType: "memo",
                    isInvitation: false,
                    isMention: true,
                    isSpaceUpdate: false
                }
                detailOverflow.open()
                compare(browserMenuItem.visible, false)
                compare(copyMenuItem.visible, false)
                detailOverflow.close()

                // 7. Whiteboard notification card opens natively (forceBrowser === false) with Open in Browser secondary
                mockActivity.openCount = 0
                mockActivity.selectedNotificationId = "notif-2"
                mockActivity.selectedNotification = {
                    notificationId: "notif-2",
                    category: "Whiteboard",
                    kind: "post_published",
                    title: "Liam Patel · Circular Mobility System Map",
                    body: "Published a new whiteboard.",
                    actorName: "Liam Patel",
                    actorAvatarMxc: "",
                    actorAvatarMonogram: "LP",
                    actorAvatarColorIndex: 2,
                    isRead: false,
                    timestampText: "45m ago",
                    fullTimestampText: "Today · 05:50",
                    effectiveUrl: "https://alkem.io/circular-cities/collaboration/mobility-map",
                    targetType: "whiteboard",
                    isInvitation: false,
                    isMention: false,
                    isSpaceUpdate: false
                }
                compare(primaryBtn.text, ClarityStrings.feedOpenWhiteboard)
                detailOverflow.open()
                compare(browserMenuItem.visible, true)
                detailOverflow.close()
                primaryBtn.clicked()
                compare(mockActivity.openCount, 1)
                compare(mockActivity.lastForceBrowser, false)
            } finally {
                detail.destroy()
                sidebar.destroy()
                mockActivity.destroy()
            }
        }

        function test_whiteboard_window_chrome_hud_and_board_commands() {
            // Verify generated scope:"board" viewer & editing commands exist
            compare(ClarityCommands.chord_boardZoomIn, "Ctrl++")
            compare(ClarityCommands.chord_boardZoomOut, "Ctrl+-")
            compare(ClarityCommands.chord_boardZoomReset, "Ctrl+0")
            compare(ClarityCommands.chord_boardZoomFit, "Shift+1")
            compare(ClarityCommands.chord_boardNextFrame, "PageDown")
            compare(ClarityCommands.chord_boardPrevFrame, "PageUp")
            compare(ClarityCommands.chord_boardExportPdf, "Ctrl+Shift+E")
            compare(ClarityCommands.chord_boardFind, "Ctrl+F")
            compare(ClarityCommands.chord_boardZoomSelection, "Shift+2")
            compare(ClarityCommands.chord_boardToolRectangle, "R|2")
            compare(ClarityCommands.chord_boardUndo, "Ctrl+Z")
            compare(ClarityCommands.chord_boardGroup, "Ctrl+G")
            compare(ClarityCommands.chord_boardDuplicate, "Ctrl+D")
            compare(ClarityCommands.chord_boardToggleSnap, "Alt+S")

            const mockBoardCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string documentId: "doc-board-test"
                    property string title: "Circular Mobility System Map"
                    property string contextLine: "Whiteboard · Circular Cities Hub"
                    property string browserUrl: "https://alkem.io/circular-cities/collaboration/mobility-map"
                    property string phase: "live"
                    property string saveState: "saved"
                    property string banner: ""
                    property bool editable: false
                    property bool viewOnly: true
                    property bool hasUnsavedEdits: false
                    property bool closingBlocked: false
                    property string activeTool: "select"
                    property bool toolLocked: false
                    property int selectionCount: 0
                    property bool selectionLocked: false
                    property bool selectionGrouped: false
                    property bool canUndo: false
                    property bool canRedo: false
                    property bool gridEnabled: false
                    property bool snapEnabled: true
                    property string cursorKind: "default"
                    property var styleValues: ({ strokeColor: "#1A1D21", backgroundColor: "#E6F7FA", fillStyle: "solid", strokeWidth: 2, strokeStyle: "solid", roughness: 1, rounded: true, opacity: 100, arrowType: "curved", endArrowhead: "arrow", fontSize: 20, fontFamily: 2, textAlign: "left" })
                    property var styleMixedFields: []
                    property bool showStyleInspector: false
                    property bool hasTextEdit: false
                    property var activeTextEdit: ({})
                    property bool minimapActive: false
                    property string selectedImageId: ""
                    property bool selectedImageHasCrop: false
                    property string selectedElbowId: ""
                    property var selectedElbowInteriorSegments: []
                    property var selectedElbowPinnedSegments: []
                    property int activeFrameIndex: 0
                    property string followedClientId: ""
                    property string followedUserName: ""
                    property string statusToast: ""
                    property string findQuery: ""
                    property int findMatchCount: 0
                    property int findCurrentIndex: -1
                    property string findCurrentSnippet: ""
                    property var activeTimer: ({ active: true, startedBy: "Maya Lin", remainingSeconds: 272, formattedText: "04:32" })
                    property var frames: [
                        { frameId: "frame-core", name: "1 · Urban Mobility Core", index: 0 },
                        { frameId: "frame-pilots", name: "2 · Regional Pilots", index: 1 }
                    ]
                    property var collaborators: [
                        { clientId: "5101", name: "Maya Lin", monogram: "ML", color: "#2B6CB0", isFollowed: false, hasViewport: true }
                    ]
                    property int fitSceneCount: 0
                    property string lastFollowed: ""
                    property string lastTool: ""
                    property int toolLockToggleCount: 0
                    property string lastCommand: ""
                    property int minimapRefreshCount: 0
                    property int findNextCount: 0
                    property int findPrevCount: 0
                    property int findClearCount: 0
                    property int cropCount: 0
                    property int resetCropCount: 0
                    property int pinMidCount: 0
                    property int resetPinsCount: 0
                    property int discardCount: 0
                    property int reloadSavedCount: 0
                    property string lastCommittedText: ""
                    signal textEditSessionStarted(string elementId, string initialText)
                    function refreshDocumentInfo() {}
                    function refreshMinimap() { minimapRefreshCount += 1 }
                    function cropSelectedImage() { cropCount += 1; selectedImageHasCrop = true }
                    function resetSelectedImageCrop() { resetCropCount += 1; selectedImageHasCrop = false }
                    function pinMiddleElbowSegment() { pinMidCount += 1; selectedElbowPinnedSegments = [3] }
                    function resetAllElbowPins() { resetPinsCount += 1; selectedElbowPinnedSegments = [] }
                    function discardLocalEdits() { discardCount += 1 }
                    function reloadSaved() { reloadSavedCount += 1 }
                    function setFindQuery(q, nav) { findQuery = q; findMatchCount = q.length > 0 ? 2 : 0; findCurrentIndex = q.length > 0 ? 0 : -1 }
                    function findNext() { findNextCount += 1; if (findMatchCount > 0) findCurrentIndex = (findCurrentIndex + 1) % findMatchCount }
                    function findPrev() { findPrevCount += 1; if (findMatchCount > 0) findCurrentIndex = (findCurrentIndex - 1 + findMatchCount) % findMatchCount }
                    function clearFind() { findClearCount += 1; findQuery = ""; findMatchCount = 0; findCurrentIndex = -1 }
                    function fitScene() { fitSceneCount += 1 }
                    function fitSelection() {}
                    function fitFrame(id) {}
                    function stepFrame(d) {}
                    function followCollaborator(id) { lastFollowed = id; followedClientId = id; followedUserName = "Maya Lin" }
                    function stopFollowing() { followedClientId = ""; followedUserName = "" }
                    function setTool(t) { lastTool = t; activeTool = t }
                    function toggleToolLocked() { toolLockToggleCount += 1; toolLocked = !toolLocked }
                    function sendSimpleCommand(cmd) { lastCommand = cmd }
                    function applyStylePatch(patch) {}
                    function commitTextEdit(id, txt) { lastCommittedText = txt; hasTextEdit = false }
                    function cancelTextEdit() { hasTextEdit = false }
                    function sendReaction(emoji, x, y) {}
                    function startTimer(secs) {}
                    function cancelTimer() {}
                    function openInBrowser() {}
                    function copyLinkToClipboard() {}
                    function retry() {}
                }
            `, testRoot)

            const win = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.App
                WhiteboardWindow { visible: false; width: 960; height: 640 }
            `, testRoot)

            try {
                win.docController = mockBoardCtrl
                win.documentId = "doc-board-test"

                const hdrTitle = findChild(win.contentItem, "whiteboardHeaderTitle")
                const statusPill = findChild(win.contentItem, "whiteboardStatusPill")
                const statusText = findChild(win.contentItem, "whiteboardStatusText")
                const reactionsBtn = findChild(win.contentItem, "whiteboardReactionsBtn")
                const toolPalette = findChild(win.contentItem, "whiteboardToolPalette")
                const styleInspector = findChild(win.contentItem, "whiteboardStyleInspector")
                const mixedStroke = findChild(win.contentItem, "boardStyleMixedStroke")
                const mixedFill = findChild(win.contentItem, "boardStyleMixedFill")
                const opacityValue = findChild(win.contentItem, "boardStyleOpacityValue")
                const bannerExportBtn = findChild(win.contentItem, "boardBannerExportBtn")
                const bannerReloadBtn = findChild(win.contentItem, "boardBannerReloadBtn")
                const bannerTryAgainBtn = findChild(win.contentItem, "boardBannerTryAgainBtn")
                const textOverlay = findChild(win.contentItem, "whiteboardInlineTextOverlay")
                const timerText = findChild(win.contentItem, "whiteboardTimerText")
                const canvas = findChild(win.contentItem, "whiteboardCanvas")
                const zoomInBtn = findChild(win.contentItem, "boardHudZoomInBtn")
                const zoomResetBtn = findChild(win.contentItem, "boardHudZoomResetBtn")
                const fitBtn = findChild(win.contentItem, "boardHudFitBtn")
                const gridBtn = findChild(win.contentItem, "boardHudGridBtn")
                const minimapBtn = findChild(win.contentItem, "boardHudMinimapBtn")
                const minimapCard = findChild(win.contentItem, "whiteboardMinimapCard")
                const findBar = findChild(win.contentItem, "whiteboardFindBar")
                const findCounter = findChild(win.contentItem, "whiteboardFindCounter")
                const findNextBtn = findChild(win.contentItem, "boardFindNextBtn")
                const findPrevBtn = findChild(win.contentItem, "boardFindPrevBtn")
                const findCloseBtn = findChild(win.contentItem, "boardFindCloseBtn")
                const inlineEdit = findChild(win.contentItem, "whiteboardInlineTextEdit")
                const rectBtn = findChild(win.contentItem, "boardToolBtn_rectangle")
                const lockBtn = findChild(win.contentItem, "boardToolLockBtn")

                verify(hdrTitle !== null && statusPill !== null && statusText !== null && canvas !== null)
                compare(hdrTitle.text, "Circular Mobility System Map")
                compare(timerText.text, "04:32")

                // 1. Connecting state shows "Connecting…" (NEVER "View only")
                mockBoardCtrl.phase = "connecting"
                mockBoardCtrl.viewOnly = false
                mockBoardCtrl.editable = false
                compare(statusText.text, ClarityStrings.docStatusConnecting)

                // 2. Read-only mode hides edit chrome + Reactions button and shows "View only"
                mockBoardCtrl.phase = "live"
                mockBoardCtrl.viewOnly = true
                mockBoardCtrl.editable = false
                compare(statusText.text, ClarityStrings.boardViewOnly)
                compare(toolPalette.visible, false)
                compare(styleInspector.visible, false)
                compare(reactionsBtn.visible, false)

                // 3. Writable mode shows calm "Saved" pill, Reactions, single floating Tool Palette, contextual Style Inspector
                mockBoardCtrl.editable = true
                mockBoardCtrl.viewOnly = false
                compare(statusText.text, ClarityStrings.docStatusSaved)
                compare(toolPalette.visible, true)
                compare(reactionsBtn.visible, true)
                compare(styleInspector.visible, false)

                rectBtn.clicked()
                compare(mockBoardCtrl.lastTool, "rectangle")
                lockBtn.clicked()
                compare(mockBoardCtrl.toolLockToggleCount, 1)

                // 4. Multi-selection surfaces Style Inspector + "Mixed" badges + 0..100 opacity scale (including 0%)
                mockBoardCtrl.selectionCount = 3
                mockBoardCtrl.showStyleInspector = true
                mockBoardCtrl.styleMixedFields = ["strokeColor", "backgroundColor"]
                compare(styleInspector.visible, true)
                compare(mixedStroke.visible, true)
                compare(mixedFill.visible, true)
                compare(opacityValue.text, "100%")
                mockBoardCtrl.styleValues = { strokeColor: "#1A1D21", backgroundColor: "#E6F7FA", fillStyle: "solid", strokeWidth: 2, strokeStyle: "solid", roughness: 1, rounded: true, opacity: 0, arrowType: "curved", endArrowhead: "arrow", fontSize: 20, fontFamily: 2, textAlign: "left" }
                compare(opacityValue.text, "0%")

                // 5. Banner action matrix: editsNotSaved shows Export + Reload (no Try Again);
                //    accessChangedWithLocalEdits "Discard" calls reloadSaved() (live board!);
                //    close dialog "Discard and Close" calls discardLocalEdits()!
                const bannerDiscardBtn = findChild(win.contentItem, "boardBannerDiscardBtn")
                const dialogDiscardBtn = findChild(win, "unsavedBoardDiscardBtn")
                mockBoardCtrl.banner = "editsNotSaved"
                compare(bannerExportBtn.visible, true)
                compare(bannerReloadBtn.visible, true)
                compare(bannerTryAgainBtn.visible, false)
                mockBoardCtrl.banner = "accessChangedWithLocalEdits"
                compare(bannerDiscardBtn.visible, true)
                bannerDiscardBtn.clicked()
                compare(mockBoardCtrl.reloadSavedCount, 1)
                compare(mockBoardCtrl.discardCount, 0)
                mockBoardCtrl.banner = "journalRestored"
                compare(bannerExportBtn.visible, false)
                compare(bannerReloadBtn.visible, false)
                compare(bannerTryAgainBtn.visible, false)
                mockBoardCtrl.banner = ""
                verify(dialogDiscardBtn !== null)
                dialogDiscardBtn.clicked()
                compare(mockBoardCtrl.discardCount, 1)

                // 6. Minimap toggle button (visibility-gated minimapActive) & Find on Canvas bar
                compare(minimapCard.visible, false)
                compare(mockBoardCtrl.minimapActive, false)
                minimapBtn.clicked()
                compare(minimapCard.visible, true)
                compare(mockBoardCtrl.minimapActive, true)

                // 6b. Authoritative Image Crop & Elbow Segment Inspector sections
                const imgSection = findChild(win.contentItem, "boardStyleImageCropSection")
                const cropBtn = findChild(win.contentItem, "boardCropImageBtn")
                const resetCropBtn = findChild(win.contentItem, "boardResetCropBtn")
                const elbowSection = findChild(win.contentItem, "boardStyleElbowSection")
                const pinMidBtn = findChild(win.contentItem, "boardPinMidSegmentBtn")
                const resetPinsBtn = findChild(win.contentItem, "boardResetPinsBtn")
                compare(imgSection.visible, false)
                compare(elbowSection.visible, false)
                mockBoardCtrl.selectedImageId = "el-image-brand"
                compare(imgSection.visible, true)
                cropBtn.clicked()
                compare(mockBoardCtrl.cropCount, 1)
                resetCropBtn.clicked()
                compare(mockBoardCtrl.resetCropCount, 1)
                mockBoardCtrl.selectedImageId = ""
                mockBoardCtrl.selectedElbowId = "el-arrow-1"
                mockBoardCtrl.selectedElbowInteriorSegments = [2, 3, 4]
                compare(elbowSection.visible, true)
                pinMidBtn.clicked()
                compare(mockBoardCtrl.pinMidCount, 1)
                resetPinsBtn.clicked()
                compare(mockBoardCtrl.resetPinsCount, 1)
                mockBoardCtrl.selectedElbowId = ""
                mockBoardCtrl.selectedElbowInteriorSegments = []

                compare(findBar.visible, false)
                win.openFindBar("Pilot", false)
                compare(findBar.visible, true)
                compare(findCounter.text, "1 / 2")
                findNextBtn.clicked()
                compare(mockBoardCtrl.findNextCount, 1)
                compare(findCounter.text, "2 / 2")
                findPrevBtn.clicked()
                compare(mockBoardCtrl.findPrevCount, 1)
                compare(findCounter.text, "1 / 2")
                findCloseBtn.clicked()
                compare(findBar.visible, false)
                compare(mockBoardCtrl.findClearCount, 1)

                // 7. Inline TextEdit overlay appears when editable && hasTextEdit, and commits on close!
                compare(textOverlay.visible, false)
                mockBoardCtrl.activeTextEdit = { elementId: "el-t1", text: "Hello", x: 100, y: 120, width: 160, height: 40, fontSize: 18, angle: 0 }
                mockBoardCtrl.hasTextEdit = true
                mockBoardCtrl.textEditSessionStarted("el-t1", "Hello")
                compare(textOverlay.visible, true)
                inlineEdit.text = "Hello Updated"
                win.show()
                waitForRendering(win.contentItem)
                win.close()
                compare(mockBoardCtrl.lastCommittedText, "Hello Updated")

                const initialZoom = canvas.zoom
                zoomInBtn.clicked()
                verify(canvas.zoom > initialZoom)
                zoomResetBtn.clicked()
                fuzzyCompare(canvas.zoom, 1.0, 0.01)

                gridBtn.clicked()
                compare(mockBoardCtrl.lastCommand, "toggleGrid")

                fitBtn.clicked()
                compare(mockBoardCtrl.fitSceneCount, 1)
            } finally {
                win.destroy()
                mockBoardCtrl.destroy()
            }
        }

        function test_wp_m7_spaces_poll_submit_review_activity_briefing_and_wopi_window() {
            // 1. SpaceWorkCanvas: Poll enforces min_choices/max_choices + explicit Submit (NEVER auto-votes) + PlainText!
            const mockSpaceCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: "space-coastal"
                    property string spaceScope: "all"
                    property string activeSpaceStageId: ""
                    property bool spaceReviewMode: false
                    property bool spaceDiscussionVisible: false
                    property bool hasReturnTarget: false
                    property var returnTarget: ({})
                    property var continueWorkingItems: []
                    property var activePostResponses: []
                    property int activeResponseIndex: -1
                    property var activeResponseDetail: ({})
                    property string spaceUpdatesRoomId: ""
                    property var spaceUpdatesTimeline: null
                    property int submitCount: 0
                    property var lastSubmittedOptions: []
                    property string lastQuotedText: ""
                    property string lastOpenedDocId: ""
                    property var activePostDetail: ({
                        id: "post-poll-1",
                        title: "<img src='https://evil.example/x.png'> Choose a pilot location",
                        tagline: "Pick up to two districts.",
                        description: "Click Submit to record your vote.",
                        content_kind: "poll",
                        response_count: 3,
                        author: { display_name: "<b>Maya Lin</b>", avatar_monogram: "ML", avatar_color_index: 1 },
                        room: { id: "room-poll-comments", kind: "comments", message_count: 3 },
                        poll: {
                            question: "Which districts?",
                            status: "open",
                            allows_multiple: true,
                            min_choices: 1,
                            max_choices: 2,
                            total_votes: 10,
                            my_votes: [],
                            options: [
                                { id: "o1", value: "Rotterdam South", votes: 5, percentage: 50, mine: false },
                                { id: "o2", value: "Zeeland Delta", votes: 3, percentage: 30, mine: false },
                                { id: "o3", value: "North Pier", votes: 2, percentage: 20, mine: false }
                            ]
                        }
                    })
                    signal pollVoteFinished(string postId, bool ok)
                    signal spaceUpdatesSendFinished(bool ok)
                    function submitPollVote(pid, opts) {
                        submitCount += 1
                        lastSubmittedOptions = opts
                        pollVoteFinished(pid, true)
                    }
                    function enterReviewMode(pid) { spaceReviewMode = true }
                    function quoteInSpaceDiscussion(txt, rid, title) { lastQuotedText = txt }
                    function openSpaceDiscussion(rid, title, kind) { spaceDiscussionVisible = true }
                    function closeSpaceDiscussion() { spaceDiscussionVisible = false }
                    function openSpaceDocument(did, dt, title, url, rid) { lastOpenedDocId = did }
                    function evaluatePollSelection(minC, maxC, allowsMulti, selCount) {
                        const effMin = Math.max(1, minC)
                        const effMax = allowsMulti ? maxC : 1
                        return {
                            canSubmit: selCount >= effMin && (effMax === 0 || selCount <= effMax),
                            effectiveMin: effMin,
                            effectiveMax: effMax,
                            hintKind: (!allowsMulti || effMax === 1) ? "exact_one" : (effMax === effMin ? "exact_count" : "range")
                        }
                    }
                }
            `, testRoot)
            verify(mockSpaceCtrl !== null)

            const canvasComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceWorkCanvas.qml")
            compare(canvasComp.status, Component.Ready)
            const canvas = canvasComp.createObject(testRoot, { appController: mockSpaceCtrl, width: 720, height: 640 })
            verify(canvas !== null)
            try {
                waitForRendering(canvas)
                const titleTxt = findChild(canvas, "spacePostTitleText")
                const authorTxt = findChild(canvas, "spacePostAuthorName")
                const submitBtn = findChild(canvas, "spacePollSubmitBtn")
                verify(titleTxt !== null && authorTxt !== null && submitBtn !== null)
                compare(titleTxt.textFormat, Text.PlainText)
                compare(authorTxt.textFormat, Text.PlainText)

                // Initially no option selected -> Submit disabled (min_choices = 1)
                compare(submitBtn.enabled, false)
                compare(mockSpaceCtrl.submitCount, 0)

                // Selecting options NEVER auto-votes; enforces max_choices = 2
                canvas.togglePollOption("o1")
                compare(mockSpaceCtrl.submitCount, 0)
                compare(submitBtn.enabled, true)
                canvas.togglePollOption("o2")
                compare(canvas.selectedPollOptionIds.length, 2)
                canvas.togglePollOption("o3")
                compare(canvas.selectedPollOptionIds.length, 2) // capped at max_choices = 2!

                // Explicit Submit sends exact selected options
                submitBtn.clicked()
                compare(mockSpaceCtrl.submitCount, 1)
                compare(mockSpaceCtrl.lastSubmittedOptions.length, 2)
                compare(mockSpaceCtrl.lastSubmittedOptions[0], "o1")
                compare(mockSpaceCtrl.lastSubmittedOptions[1], "o2")

                // Quote in discussion button wires cleanly
                const quoteBtn = findChild(canvas, "spaceQuoteInDiscussionBtn")
                verify(quoteBtn !== null)
                quoteBtn.clicked()
                compare(mockSpaceCtrl.lastQuotedText, "Pick up to two districts.")
            } finally {
                canvas.destroy()
                mockSpaceCtrl.destroy()
            }

            // 2. SpaceDiscussionDrawer: PlainText security + Styled Quote block + Quote prefill
            const discModel = Qt.createQmlObject(`
                import QtQuick 6.8
                ListModel {
                    ListElement {
                        messageId: "dm-1"
                        senderName: "<img src='x'> Maya"
                        senderAvatarMxc: ""
                        senderAvatarMonogram: "ML"
                        senderAvatarColorIndex: 1
                        isSelf: false
                        timeText: "14:20"
                        bodyPlain: "> \\"€40k pilot cap\\"\\n\\n<img src='https://evil.example/p.png'> Check D14"
                        displayBodyPlain: "> \\"€40k pilot cap\\"\\n\\n<img src='https://evil.example/p.png'> Check D14"
                        mediaFilename: ""
                        mediaFriendlyLabel: ""
                    }
                }
            `, testRoot)
            const discComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceDiscussionDrawer.qml")
            compare(discComp.status, Component.Ready)
            const disc = discComp.createObject(testRoot, {
                drawerTitle: "<b>Budget</b>",
                timelineModel: discModel,
                highlightedMessageId: "dm-1",
                roomId: "room-doc-1",
                width: 340,
                height: 440
            })
            verify(disc !== null)
            try {
                waitForRendering(disc)
                tryVerify(() => findChild(disc, "spaceDiscussionBodyText") !== null, 1000)
                const dTitle = findChild(disc, "spaceDiscussionTitleText")
                const dSender = findChild(disc, "spaceDiscussionSenderText")
                const dQuoteCard = findChild(disc, "spaceDiscussionQuoteCard")
                const dQuoteTxt = findChild(disc, "spaceDiscussionQuoteText")
                const dBody = findChild(disc, "spaceDiscussionBodyText")
                const dInput = findChild(disc, "spaceDiscussionInput")
                verify(dTitle !== null && dSender !== null && dQuoteCard !== null &&
                       dQuoteTxt !== null && dBody !== null && dInput !== null)
                compare(dTitle.textFormat, Text.PlainText)
                compare(dSender.textFormat, Text.PlainText)
                compare(dQuoteCard.visible, true)
                compare(dQuoteTxt.textFormat, Text.PlainText)
                compare(dQuoteTxt.text, "€40k pilot cap")
                compare(dBody.textFormat, Text.PlainText)
                compare(dBody.text, "<img src='https://evil.example/p.png'> Check D14")
                disc.applyQuotePrefill("> €40k pilot cap\n\n")
                compare(dInput.text, "> €40k pilot cap\n\n")
            } finally {
                disc.destroy()
                discModel.destroy()
            }

            // 3. WopiDocumentWindow: View-only badge hidden on load error, Open-in-browser hidden when !hasWebUrl
            const mockWopi = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string documentId: "doc-office-readonly"
                    property string docType: "office_sheet"
                    property string title: "<img src='x'> Q3 Pilot Budget"
                    property string editorUrl: "https://office.alkem.io/browser/dist/cool.html"
                    property string verifiedHost: "office.alkem.io"
                    property string webUrl: "https://alkem.io/coastal/documents/q3-pilot-budget"
                    property bool hasWebUrl: true
                    property bool canEdit: false
                    property string editDeniedReason: "You have view-only access."
                    property bool loading: false
                    property string errorText: ""
                    property bool hasDiscussion: true
                    property bool discussionVisible: false
                    property string discussionRoomId: "room-doc-office-budget"
                    property var discussionTimeline: null
                    property int reloadCalls: 0
                    property int closeCalls: 0
                    signal discussionSendFinished(bool ok)
                    function reloadSession() { reloadCalls += 1 }
                    function openInBrowser() {}
                    function toggleDiscussion() { discussionVisible = !discussionVisible }
                    function sendDiscussionMessage(t) { discussionSendFinished(true) }
                    function closeSession() { closeCalls += 1 }
                }
            `, testRoot)
            const wopiComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Documents/WopiDocumentWindow.qml")
            compare(wopiComp.status, Component.Ready)
            const wopiWin = wopiComp.createObject(testRoot, {
                appController: mockApp,
                docController: mockWopi,
                documentId: "doc-office-readonly"
            })
            verify(wopiWin !== null)
            try {
                const wTitle = findChild(wopiWin.contentItem, "wopiWindowTitleText")
                const wViewOnly = findChild(wopiWin.contentItem, "wopiViewOnlyBadge")
                const wHost = findChild(wopiWin.contentItem, "wopiVerifiedHostBadge")
                const wOpenBrowserMenu = findMenuItemByName(wopiWin, "wopiOverflowMenu", "wopiOpenBrowserMenuItem")
                const wReloadMenu = findMenuItemByName(wopiWin, "wopiOverflowMenu", "wopiReloadMenuItem")
                const wDiscToggle = findChild(wopiWin.contentItem, "wopiDiscussionToggleBtn")
                const wDiscDrawer = findChild(wopiWin.contentItem, "wopiDiscussionDrawer")
                const wFallbackMsg = findChild(wopiWin.contentItem, "wopiFallbackMessage")
                verify(wTitle !== null && wViewOnly !== null && wHost !== null &&
                       wOpenBrowserMenu !== null && wReloadMenu !== null &&
                       wDiscToggle !== null && wDiscDrawer !== null)

                compare(wTitle.textFormat, Text.PlainText)
                compare(wViewOnly.visible, true)
                const wopiOverflow = findChild(wopiWin, "wopiOverflowMenu")
                verify(wopiOverflow !== null)
                wopiOverflow.open()
                compare(wOpenBrowserMenu.visible, true)
                wopiOverflow.close()
                compare(wHost.visible, true)
                compare(wDiscDrawer.visible, false)
                // WP-M7-1e: ONE `View only` badge + clean `officeFallbackUnavailable` copy!
                verify(findChild(wopiWin.contentItem, "wopiFallbackAccessBadge") === null)
                if (wFallbackMsg) compare(wFallbackMsg.text, ClarityStrings.officeFallbackUnavailable)

                // Keep View-only badge visible during background refresh error when editorUrl is loaded
                mockWopi.errorText = "Network offline"
                compare(wViewOnly.visible, true)
                mockWopi.editorUrl = ""
                compare(wViewOnly.visible, false)
                mockWopi.editorUrl = "https://office.alkem.io/browser/dist/cool.html"
                mockWopi.errorText = ""
                compare(wViewOnly.visible, true)
                mockWopi.hasWebUrl = false
                wopiOverflow.open()
                compare(wOpenBrowserMenu.visible, false)
                wopiOverflow.close()

                wReloadMenu.triggered()
                compare(mockWopi.reloadCalls, 1)

                wDiscToggle.clicked()
                compare(mockWopi.discussionVisible, true)
                compare(wDiscDrawer.visible, true)
            } finally {
                wopiWin.destroy()
                mockWopi.destroy()
            }

            // 4. WP-M7-1e: Activity Poll live ballot renders ONLY in ActivityDetailPane (NEVER duplicated in list!)
            const pollDetailMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string selectedNotificationId: "poll:post-poll-1"
                    property var notifications: ListModel {
                        property string filter: "all"
                        property int unreadCount: 0
                        property bool loading: false
                        property bool loadFailed: false
                        property bool hasNextPage: false
                    }
                    property var selectedActivityPoll: ({
                        id: "post-poll-1",
                        title: "Single-choice poll",
                        space_id: "space-coastal",
                        space_title: "Coastal Lab",
                        poll: {
                            question: "Single-choice poll",
                            status: "open",
                            allows_multiple: false,
                            min_choices: 1,
                            max_choices: 1,
                            results_visibility: "hidden",
                            total_votes: 5,
                            my_votes: [],
                            options: [
                                { id: "o1", value: "Option A", votes: 3, percentage: 60 },
                                { id: "o2", value: "Option B", votes: 2, percentage: 40 }
                            ]
                        }
                    })
                    function selectNotification(id) {}
                    function markAllNotificationsRead() {}
                    function refreshNotificationsFeed(a) {}
                    function submitPollVote(pid, ids) {}
                    function shouldShowPollResults(hasVoted, vis, hasCounts) {
                        return hasCounts && (hasVoted || vis === "visible")
                    }
                    function shouldShowPollTotal(hasVoted, vis, hasTotal) {
                        return hasTotal && (hasVoted || vis !== "hidden")
                    }
                    function evaluatePollSelection(minC, maxC, allowsMulti, selCount) {
                        const effMin = Math.max(1, minC)
                        const effMax = allowsMulti ? maxC : 1
                        let hintKind = "exact_one"
                        if (!allowsMulti || effMax === 1) hintKind = "exact_one"
                        else if (effMax === 0) hintKind = "at_least"
                        else if (effMax === effMin) hintKind = "exact_count"
                        else hintKind = "range"
                        return {
                            canSubmit: selCount >= effMin && (effMax === 0 || selCount <= effMax),
                            effectiveMin: effMin,
                            effectiveMax: effMax,
                            hintKind: hintKind
                        }
                    }
                }
            `, testRoot)
            const detailComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/ActivityDetailPane.qml")
            compare(detailComp.status, Component.Ready)
            const pollDetailPane = detailComp.createObject(testRoot, { appController: pollDetailMock, width: 720, height: 540 })
            verify(pollDetailPane !== null)
            try {
                waitForRendering(pollDetailPane)
                const pollMeta = findChild(pollDetailPane, "activityDetailPollMeta")
                verify(pollMeta !== null)
                verify(pollMeta.text.indexOf("Choose 1") >= 0)
                verify(pollMeta.text.indexOf(ClarityStrings.spacesPollResultsHidden) >= 0)
                // Hidden results before vote MUST NOT leak total vote count!
                verify(pollMeta.text.indexOf("5 votes") < 0)
                pollDetailMock.selectedActivityPoll = {
                    id: "post-poll-1",
                    title: "Range poll",
                    space_id: "space-coastal",
                    space_title: "Coastal Lab",
                    poll: {
                        question: "Range poll",
                        status: "open",
                        allows_multiple: true,
                        min_choices: 1,
                        max_choices: 2,
                        results_visibility: "visible",
                        my_votes: [],
                        options: [{ id: "o1", value: "A" }, { id: "o2", value: "B" }]
                    }
                }
                verify(pollMeta.text.indexOf("Choose 1\u20132") >= 0)
                pollDetailMock.selectedActivityPoll = {
                    id: "post-poll-1",
                    title: "Min-only poll",
                    space_id: "space-coastal",
                    space_title: "Coastal Lab",
                    poll: {
                        question: "Min-only poll",
                        status: "open",
                        allows_multiple: true,
                        min_choices: 2,
                        max_choices: 0,
                        results_visibility: "visible",
                        my_votes: [],
                        options: [{ id: "o1", value: "A" }, { id: "o2", value: "B" }]
                    }
                }
                verify(pollMeta.text.indexOf("Choose at least 2") >= 0)
            } finally {
                pollDetailPane.destroy()
                pollDetailMock.destroy()
            }

            // 5. Opus R3 #4: ClarityPill emoji Text enforces Text.PlainText
            const pill = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.Clarity
                ClarityPill { emoji: "<b>!</b>"; text: "Test" }
            `, testRoot)
            verify(pill !== null)
            try {
                let checkedEmojiPlainText = false
                const findTextNodes = (item) => {
                    if (!item) return
                    if (item.text === "<b>!</b>") {
                        compare(item.textFormat, Text.PlainText)
                        checkedEmojiPlainText = true
                    }
                    const kids = item.children || []
                    for (let i = 0; i < kids.length; ++i) findTextNodes(kids[i])
                }
                findTextNodes(pill.contentItem)
                compare(checkedEmojiPlainText, true)
            } finally {
                pill.destroy()
            }

            // 6. WP-M7-1c: ClarityLinkText XSS security + clickable standalone autolinks in Comments
            const linkTextObj = Qt.createQmlObject(`
                import QtQuick 6.8
                import Alkemio.Clarity
                ClarityLinkText { width: 320 }
            `, testRoot)
            verify(linkTextObj !== null)
            try {
                let activatedUrl = ""
                linkTextObj.linkClicked.connect((u) => { activatedUrl = u })

                // Untrusted HTML with attribute-embedded URL stays strictly Text.PlainText!
                linkTextObj.plainText = "<img src='https://evil.example/p.png'> Check D14"
                compare(linkTextObj.hasLinks, false)
                compare(linkTextObj.textFormat, Text.PlainText)
                compare(linkTextObj.text, "<img src='https://evil.example/p.png'> Check D14")

                // Standalone URL with surrounding untrusted HTML escapes tags first, links ONLY the URL!
                linkTextObj.plainText = "<b>Check</b> https://alkem.io/coastal/documents/doc-pdf-brief."
                compare(linkTextObj.hasLinks, true)
                compare(linkTextObj.textFormat, Text.StyledText)
                verify(linkTextObj.text.indexOf("&lt;b&gt;Check&lt;/b&gt;") >= 0)
                verify(linkTextObj.text.indexOf("<b>") < 0)
                verify(linkTextObj.text.indexOf("<a href=\"https://alkem.io/coastal/documents/doc-pdf-brief\">") >= 0)

                // Opus R2 #3: Query-string `&` MUST NOT be corrupted to `&amp;` when clicked via Qt StyledText,
                // AND case-insensitive `HTTPS://` matches cleanly!
                activatedUrl = ""
                linkTextObj.plainText = "HTTPS://alkem.io/a?x=1&y=2"
                compare(linkTextObj.hasLinks, true)
                compare(linkTextObj.textFormat, Text.StyledText)
                verify(linkTextObj.text.indexOf("href=\"HTTPS://alkem.io/a?x=1&y=2\"") >= 0)
                verify(linkTextObj.text.indexOf(">HTTPS://alkem.io/a?x=1&amp;y=2</a>") >= 0)
                waitForRendering(linkTextObj)
                compare(linkTextObj.linkAt(linkTextObj.width * 0.25, linkTextObj.height * 0.5),
                        "HTTPS://alkem.io/a?x=1&y=2")
                mouseClick(linkTextObj, linkTextObj.width * 0.25, linkTextObj.height * 0.5)
                compare(activatedUrl, "HTTPS://alkem.io/a?x=1&y=2")
            } finally {
                linkTextObj.destroy()
            }

            // 7. WP-M7-1c: Native PdfDocumentWindow chrome, Page X of Y, zoom, Open-in-browser gating & Discussion drawer
            const mockPdf = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string documentId: "doc-pdf-test"
                    property string title: "<b>Coastal Brief.pdf</b>"
                    property string filename: "coastal-brief.pdf"
                    property string localPath: "/tmp/coastal-brief.pdf"
                    property bool loading: false
                    property string errorText: ""
                    property int pageCount: 2
                    property int currentPage: 1
                    property real zoomFactor: 1.0
                    property int renderRevision: 0
                    property bool hasWebUrl: true
                    property bool hasDiscussion: true
                    property bool discussionVisible: false
                    property var discussion: QtObject {
                        property string roomId: "room-doc-pdf-brief"
                        property var timeline: null
                        function sendMessage(t) {}
                    }
                    property int zoomInCount: 0
                    property int zoomOutCount: 0
                    property int zoomResetCount: 0
                    function zoomIn() { zoomInCount += 1; zoomFactor = 1.25 }
                    function zoomOut() { zoomOutCount += 1; zoomFactor = 1.0 }
                    function zoomReset() { zoomResetCount += 1; zoomFactor = 1.0 }
                    function setCurrentPage(p) { currentPage = p }
                    function reloadPdf() {}
                    function openInBrowser() {}
                    function toggleDiscussion() { discussionVisible = !discussionVisible }
                    function closeSession() {}
                }
            `, testRoot)
            const pdfWinComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Documents/PdfDocumentWindow.qml")
            compare(pdfWinComp.status, Component.Ready)
            const pdfWin = pdfWinComp.createObject(testRoot, {
                appController: mockApp,
                docController: mockPdf,
                documentId: "doc-pdf-test"
            })
            verify(pdfWin !== null)
            try {
                const pTitle = findChild(pdfWin.contentItem, "pdfWindowTitleText")
                const pCounter = findChild(pdfWin.contentItem, "pdfPageCounterText")
                const pZoomIn = findChild(pdfWin.contentItem, "pdfZoomInBtn")
                const pZoomReset = findChild(pdfWin.contentItem, "pdfZoomResetBtn")
                const pSave = findChild(pdfWin.contentItem, "pdfSaveBtn")
                const pOverflow = findChild(pdfWin, "pdfOverflowMenu")
                const pBrowserMenu = findMenuItemByName(pdfWin, "pdfOverflowMenu", "pdfOpenBrowserMenuItem")
                const pDiscToggle = findChild(pdfWin.contentItem, "pdfDiscussionToggleBtn")
                const pDiscDrawer = findChild(pdfWin.contentItem, "pdfDiscussionDrawer")
                verify(pTitle !== null && pCounter !== null && pZoomIn !== null && pZoomReset !== null &&
                       pSave !== null && pOverflow !== null && pBrowserMenu !== null && pDiscToggle !== null && pDiscDrawer !== null)

                compare(pTitle.textFormat, Text.PlainText)
                compare(pCounter.text, "Page 1 of 2")
                compare(pZoomReset.text, "100%")
                pZoomIn.clicked()
                compare(mockPdf.zoomInCount, 1)
                compare(pZoomReset.text, "125%")
                pZoomReset.clicked()
                compare(mockPdf.zoomResetCount, 1)
                pOverflow.open()
                compare(pBrowserMenu.visible, true)
                pOverflow.close()
                mockPdf.hasWebUrl = false
                pOverflow.open()
                compare(pBrowserMenu.visible, false)
                pOverflow.close()
                compare(pDiscDrawer.visible, false)
                pDiscToggle.clicked()
                compare(mockPdf.discussionVisible, true)
                compare(pDiscDrawer.visible, true)

                // Opus R2 #7: Zoomed PDF pages (200%) expand `contentWidth > width` and support horizontal scrolling!
                const pList = findChild(pdfWin.contentItem, "pdfPageListView")
                verify(pList !== null)
                compare(pList.flickableDirection, Flickable.HorizontalAndVerticalFlick)
                mockPdf.zoomFactor = 2.0
                verify(pList.contentWidth > pList.width)
                pList.contentX = 80
                compare(pList.contentX, 80)

                // Opus R2 #5: Error state surfaces explicit Retry + Save PDF… + Open in browser actions!
                mockPdf.pageCount = 0
                mockPdf.errorText = "PDF preview isn't available on this system."
                mockPdf.hasWebUrl = true
                const pErr = findChild(pdfWin.contentItem, "pdfErrorState")
                const pErrSave = findChild(pdfWin.contentItem, "pdfErrorSaveBtn")
                const pErrBrowser = findChild(pdfWin.contentItem, "pdfErrorBrowserBtn")
                verify(pErr !== null && pErrSave !== null && pErrBrowser !== null)
                compare(pErr.visible, true)
                compare(pErrSave.visible, true)
                compare(pErrBrowser.visible, true)
            } finally {
                pdfWin.destroy()
                mockPdf.destroy()
            }
        }

        function test_wp_m7_1d_grouped_activity_docked_memo_pdf_reload_and_unambiguous_shortcuts() {
            // 1. Generated ClarityTokens.accentText token in both Light & Dark modes
            ClarityTokens.dark = false
            compare(String(ClarityTokens.accentText).toUpperCase(), "#085968")
            ClarityTokens.dark = true
            compare(String(ClarityTokens.accentText).toUpperCase(), "#5CE1F5")
            ClarityTokens.dark = false

            // 2. Grouped Activity Reply Card: summary formatting, PlainText XSS safety, expand/collapse & single mark-all-read
            const grpApp = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string selectedNotificationId: ""
                    property var activityOpenPolls: []
                    property var lastMarkedReadIds: []
                    property var notifications: ListModel {
                        property string filter: "all"
                        property int unreadCount: 3
                        property bool loading: false
                        property bool loadFailed: false
                        property bool hasNextPage: false
                        property string lastToggledGroup: ""
                        property var briefingEntries: [
                            { entryType: "section", bucket: "moved", count: 3 },
                            {
                                entryType: "group",
                                groupId: "moved:post-coastal-callout",
                                bucket: "moved",
                                primaryItemId: "notif-r1",
                                itemIds: ["notif-r1", "notif-r2", "notif-r3"],
                                targetPostId: "post-coastal-callout",
                                targetTitle: "<b>Pilot proposals</b>",
                                actorNames: ["Sofia Morales", "Maya Lin", "Liam Patel"],
                                totalCount: 3,
                                unreadCount: 3,
                                isRead: false,
                                timestampText: "1m ago",
                                isExpanded: false,
                                primaryItem: {
                                    notificationId: "notif-r1",
                                    category: "Comment",
                                    actorName: "Sofia Morales",
                                    actorAvatarMonogram: "SM",
                                    actorAvatarColorIndex: 4
                                },
                                children: [
                                    { notificationId: "notif-r1", actorName: "<b>Sofia</b>", body: "<i>Ready</i>", timestampText: "1m ago" },
                                    { notificationId: "notif-r2", actorName: "Maya Lin", body: "Added Annex B", timestampText: "2m ago" },
                                    { notificationId: "notif-r3", actorName: "Liam Patel", body: "Confirmed schedule", timestampText: "3m ago" }
                                ]
                            }
                        ]
                        function toggleGroupExpanded(gid) {
                            lastToggledGroup = gid
                            const next = []
                            for (let i = 0; i < briefingEntries.length; ++i) {
                                const e = Object.assign({}, briefingEntries[i])
                                if (e.groupId === gid) e.isExpanded = !e.isExpanded
                                next.push(e)
                            }
                            briefingEntries = next
                        }
                    }
                    function selectNotification(id) { selectedNotificationId = id }
                    function markNotificationIdsRead(ids) { lastMarkedReadIds = ids }
                    function markAllNotificationsRead() {}
                    function refreshNotificationsFeed(a) {}
                }
            `, testRoot)
            verify(grpApp !== null)
            const feedComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/NotificationsFeedPane.qml")
            compare(feedComp.status, Component.Ready)
            const feedPane = feedComp.createObject(testRoot, { appController: grpApp, width: 340, height: 520 })
            verify(feedPane !== null)
            try {
                waitForRendering(feedPane)
                tryVerify(() => findChild(feedPane, "activityGroupCard_moved:post-coastal-callout") !== null, 1000)
                const titleTxt = findChild(feedPane, "activityGroupTitle_moved:post-coastal-callout")
                const countTxt = findChild(feedPane, "activityGroupCount_moved:post-coastal-callout")
                const toggleBtn = findChild(feedPane, "activityGroupToggleBtn_moved:post-coastal-callout")
                const childrenCol = findChild(feedPane, "activityGroupChildren_moved:post-coastal-callout")
                verify(titleTxt !== null && countTxt !== null && toggleBtn !== null && childrenCol !== null)
                // WP-M7-1e: NO inline Mark-read button on collapsed group cards!
                verify(findChild(feedPane, "activityGroupMarkReadBtn_moved:post-coastal-callout") === null)

                compare(titleTxt.textFormat, Text.PlainText)
                verify(titleTxt.text.indexOf("<b>Pilot proposals</b>") >= 0)
                verify(countTxt.text.indexOf("3 new") >= 0)
                compare(childrenCol.visible, false)

                toggleBtn.clicked()
                compare(grpApp.notifications.lastToggledGroup, "moved:post-coastal-callout")
                tryVerify(() => findChild(feedPane, "activityGroupChild_notif-r1") !== null, 1000)
            } finally {
                feedPane.destroy()
                grpApp.destroy()
            }

            // 3. Docked Memo Split View inside SpaceWorkCanvas (`Open beside` / `Showing beside ✓` + `Open in window` + 4-tier responsive strip)
            const dockMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: "space-coastal"
                    property string spaceScope: "all"
                    property string spaceUpdatesRoomId: ""
                    property var spaceUpdatesTimeline: null
                    property bool spaceReviewMode: false
                    property bool spaceDiscussionVisible: false
                    property bool hasDockedMemo: false
                    property string dockedMemoId: ""
                    property string dockedMemoTitle: "<b>Policy Sprint</b>"
                    property var dockedMemoController: null
                    property int dockCalls: 0
                    property int popoutCalls: 0
                    property int closeDockCalls: 0
                    property var activePostDetail: ({
                        id: "post-memo-1",
                        title: "Evaluation criteria",
                        tagline: "Scoring rubric",
                        content_kind: "document",
                        response_count: 0,
                        room: { id: "room-comments", message_count: 0 },
                        document: {
                            id: "doc-memo-1",
                            doc_type: "memo",
                            title: "Policy Sprint",
                            url: "https://alkem.io/coastal/doc-memo-1"
                        }
                    })
                    function dockMemoInSpace(id, t, u, r) { dockCalls += 1; dockedMemoId = id; hasDockedMemo = true }
                    function popOutDockedMemo() { popoutCalls += 1; hasDockedMemo = false; dockedMemoId = "" }
                    function closeDockedMemo() { closeDockCalls += 1; hasDockedMemo = false; dockedMemoId = "" }
                    function openSpaceDocument(id, dt, t, u, r) {}
                    function evaluatePollSelection(a, b, c, d) { return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" } }
                    function shouldShowPollResults(a, b, c) { return true }
                    function shouldShowPollTotal(a, b, c) { return true }
                }
            `, testRoot)
            const spaceComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceWorkCanvas.qml")
            compare(spaceComp.status, Component.Ready)
            const spaceCanvas = spaceComp.createObject(testRoot, { appController: dockMock, width: 960, height: 640 })
            verify(spaceCanvas !== null)
            try {
                waitForRendering(spaceCanvas)
                // WP-M7-1e: duplicate top-bar "Dock memo" button removed!
                verify(findChild(spaceCanvas, "spaceHeaderDockMemoBtn") === null)
                const dockBtn = findChild(spaceCanvas, "spaceDockMemoBtn")
                const openBtn = findChild(spaceCanvas, "spaceOpenDocumentBtn")
                const dockedPane = findChild(spaceCanvas, "spaceDockedMemoPane")
                const dockedTitle = findChild(spaceCanvas, "spaceDockedMemoTitle")
                const popoutBtn = findChild(spaceCanvas, "spaceDockedMemoPopoutBtn")
                const closeBtn = findChild(spaceCanvas, "spaceDockedMemoCloseBtn")
                const refStrip = findChild(spaceCanvas, "spaceDockedReferenceStrip")
                const fullRef = findChild(spaceCanvas, "spaceFullReferencePane")
                verify(dockBtn !== null && openBtn !== null && dockedPane !== null &&
                       dockedTitle !== null && popoutBtn !== null && closeBtn !== null &&
                       refStrip !== null && fullRef !== null)
                compare(dockBtn.visible, true)
                compare(dockBtn.text, ClarityStrings.spacesMemoOpenBeside)
                compare(openBtn.text, ClarityStrings.spacesMemoPopout)
                compare(dockedTitle.textFormat, Text.PlainText)

                dockBtn.clicked()
                compare(dockMock.dockCalls, 1)
                compare(dockMock.hasDockedMemo, true)
                compare(dockBtn.active, true)
                compare(dockBtn.text, ClarityStrings.spacesMemoShowingBeside)

                // Verify `<1340` compact docked tier switches to 1-line `From: <title> ⌄` strip!
                spaceCanvas.dockedMemoLayoutMode = "reference_strip_side_discussion"
                compare(refStrip.visible, true)
                compare(fullRef.visible, false)
                spaceCanvas.dockedMemoLayoutMode = "full_workbench"
                compare(refStrip.visible, false)
                compare(fullRef.visible, true)

                popoutBtn.clicked()
                compare(dockMock.popoutCalls, 1)
                closeBtn.clicked()
                compare(dockMock.closeDockCalls, 1)
            } finally {
                spaceCanvas.destroy()
                dockMock.destroy()
            }

            // 3b. ui-qa R2 #2: Docked 560 px MemoEditorView toolbar keeps Undo & Redo 100% visible (zero clipping!)
            const memoToolbarMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool editable: true
                    property bool canUndo: true
                    property bool canRedo: true
                    property var segmentLayout: []
                    property string findQuery: ""
                    property int findMatchCount: 0
                    property int findCurrentIndex: -1
                    property int activeFindIndex: -1
                    function undo() {}
                    function redo() {}
                }
            `, testRoot)
            const memoViewComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Documents/MemoEditorView.qml")
            compare(memoViewComp.status, Component.Ready)
            const narrowMemoView = memoViewComp.createObject(testRoot, {
                docController: memoToolbarMock,
                width: 560,
                height: 600
            })
            verify(narrowMemoView !== null)
            try {
                waitForRendering(narrowMemoView)
                const pal = findChild(narrowMemoView, "memoFormattingPalette")
                const undoBtn = findChild(narrowMemoView, "memoUndoBtn")
                const redoBtn = findChild(narrowMemoView, "memoRedoBtn")
                verify(pal !== null && undoBtn !== null && redoBtn !== null)
                compare(undoBtn.visible, true)
                compare(redoBtn.visible, true)
                verify(redoBtn.x + redoBtn.width <= pal.width)
            } finally {
                narrowMemoView.destroy()
                memoToolbarMock.destroy()
            }

            // 4. PDF Reload button + ClarityStrings.pdfSavedTo toast in PdfDocumentWindow
            const pdfReloadMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string documentId: "doc-pdf-r"
                    property string title: "Grant Brief.pdf"
                    property string filename: "grant.pdf"
                    property string localPath: "/tmp/grant.pdf"
                    property string lastSavedFilename: "grant-export.pdf"
                    property bool loading: false
                    property string errorText: ""
                    property int pageCount: 2
                    property int currentPage: 1
                    property real zoomFactor: 1.0
                    property int renderRevision: 0
                    property bool hasWebUrl: true
                    property bool hasDiscussion: false
                    property bool discussionVisible: false
                    property var discussion: null
                    property int reloadDocCalls: 0
                    property int clearErrCalls: 0
                    function reloadDocument() { reloadDocCalls += 1 }
                    function reloadPdf() {}
                    function clearError() { clearErrCalls += 1; errorText = "" }
                    function openInBrowser() {}
                    function toggleDiscussion() {}
                    function closeSession() {}
                }
            `, testRoot)
            const pdfComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Documents/PdfDocumentWindow.qml")
            compare(pdfComp.status, Component.Ready)
            const pdfWin = pdfComp.createObject(testRoot, { appController: mockApp, docController: pdfReloadMock, documentId: "doc-pdf-r" })
            verify(pdfWin !== null)
            try {
                const reloadMenuItem = findMenuItemByName(pdfWin, "pdfOverflowMenu", "pdfReloadMenuItem")
                const savedToast = findChild(pdfWin.contentItem, "pdfSavedToast")
                const savedTxt = findChild(pdfWin.contentItem, "pdfSavedToastText")
                const inlineBanner = findChild(pdfWin.contentItem, "pdfInlineErrorBanner")
                const inlineDismiss = findChild(pdfWin.contentItem, "pdfInlineDismissBtn")
                const pageList = findChild(pdfWin.contentItem, "pdfPageListView")
                verify(findChild(pdfWin.contentItem, "pdfReloadBtn") === null)
                verify(reloadMenuItem !== null && savedToast !== null && savedTxt !== null &&
                       inlineBanner !== null && inlineDismiss !== null && pageList !== null)
                compare(savedToast.visible, true)
                compare(savedTxt.textFormat, Text.PlainText)
                compare(savedTxt.text, "Saved to grant-export.pdf")
                reloadMenuItem.triggered()
                compare(pdfReloadMock.reloadDocCalls, 1)

                // Reload error with valid PDF keeps live PDF visible + shows dismissible inline banner!
                pdfReloadMock.errorText = "Temporary network error"
                compare(pageList.visible, true)
                compare(inlineBanner.visible, true)
                inlineDismiss.clicked()
                compare(pdfReloadMock.clearErrCalls, 1)
                compare(inlineBanner.visible, false)
            } finally {
                pdfWin.destroy()
                pdfReloadMock.destroy()
            }

            // 5. Unambiguous Spaces keyboard shortcuts (`ClarityCommands` chord verification)
            compare(ClarityCommands.chord_spacesOpenOutline, ClarityCommands.chord_toggleChatInfo)
            compare(ClarityCommands.chord_spacesReturnStrip, ClarityCommands.chord_nextFolder)
            compare(ClarityCommands.chord_spacesToggleDiscussion, "Ctrl+Shift+D")
            compare(ClarityCommands.chord_spacesToggleReview, "Ctrl+Shift+R")
            compare(ClarityCommands.chord_spacesExitReview, "Escape")
            compare(ClarityCommands.chord_spacesJourneyBack, "Ctrl+[")
            compare(ClarityCommands.chord_spacesToggleDockedMemo, "Ctrl+\\")
            compare(ClarityCommands.chord_spacesNextStage, "Alt+Right")
            compare(ClarityCommands.chord_spacesPrevStage, "Alt+Left")
        }

        function test_wp_m7_1e_spaces_switcher_working_list_review_parent_strip_and_queue_reader() {
            // 1. Spaces Switcher: Pin icon shows STATE (`actionPin`), `Pinned` vs `Other Spaces`,
            //    working list drops `Needs you` chip and shows deduplicated `Needs you (n)` band above `This stage`!
            const spacesMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: ""
                    property bool spacesSwitcherOpen: true
                    property var activeSpaceDetail: ({
                        summary: { id: "space-coastal", display_name: "Coastal Resilience", is_pinned_local: true }
                    })
                    property string spaceScope: "all"
                    property string activeSpaceStageId: "stage-2"
                    property var spaceVisibleStages: [
                        { id: "stage-1", name: "Collect proposals", is_current: false },
                        { id: "stage-2", name: "Evaluate submissions", is_current: true }
                    ]
                    property bool spaceReviewMode: false
                    property bool spaceOutlineVisible: false
                    property var mySpaces: [
                        { id: "space-coastal", display_name: "Coastal Resilience", is_pinned_local: true },
                        { id: "space-mobility", display_name: "Circular Mobility", is_pinned_local: false }
                    ]
                    property var pinnedSpaces: [
                        { id: "space-coastal", display_name: "Coastal Resilience", is_pinned_local: true }
                    ]
                    property var otherSpaces: [
                        { id: "space-mobility", display_name: "Circular Mobility", is_pinned_local: false }
                    ]
                    property var continueWorkingItems: []
                    property var spaceNeedsYouItems: [
                        { id: "post-poll", title: "Pilot vote", content_kind: "poll", needs_you_is_open_poll: true, needs_you_new_count: 0 }
                    ]
                    property var spaceWorkingListPosts: [
                        { id: "post-doc", title: "Evaluation criteria", content_kind: "document", stage_name: "Evaluate submissions", response_count: 2 }
                    ]
                    property var spacePosts: spaceWorkingListPosts
                    property bool spacePostsHasNextPage: false
                    property var activePostDetail: ({
                        id: "post-callout",
                        title: "Pilot location proposals",
                        tagline: "Shortlist three municipal harbors.",
                        description: "Evaluate hydrology, cost, and community support."
                    })
                    property var activePostResponses: [
                        { id: "r1", title: "Rotterdam South" },
                        { id: "r2", title: "Zeeland Delta" },
                        { id: "r3", title: "North Pier" }
                    ]
                    property bool postResponsesHasNextPage: false
                    property string activeResponseId: "r2"
                    property int activeResponseIndex: 1
                    property var activeResponseDetail: ({ id: "r2", title: "Zeeland Delta", content_kind: "text" })
                    property string activePostId: "post-doc"
                    property var expandedCallouts: ({})
                    function isReviewParentExpanded(cid) { return Boolean(expandedCallouts[cid]) }
                    function setReviewParentExpanded(cid, exp) { expandedCallouts[cid] = exp }
                    function openSpacesSidebarSwitcher() { spacesSwitcherOpen = true }
                    function closeSpacesSidebarSwitcher() { spacesSwitcherOpen = false }
                    function activateSpaceLens(id) { activeSpaceLensId = id; spacesSwitcherOpen = false }
                    function openSpaceOutline() { spaceOutlineVisible = true }
                    function setSpaceScope(s) { spaceScope = s }
                    function setSpaceStageId(s) { activeSpaceStageId = s }
                    function selectSpacePost(id) { activePostId = id }
                    function exitReviewMode() { spaceReviewMode = false }
                    function stepSpaceResponse(d) {}
                    function pinSpace(id, p) {}
                    function shouldShowPollTotal(a, b, c) { return true }
                    function shouldShowPollResults(a, b, c) { return true }
                    function evaluatePollSelection(a, b, c, d) { return { canSubmit: false, effectiveMin: 1, effectiveMax: 1, hintKind: "exact_one" } }
                }
            `, testRoot)

            const sbComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacesSidebarPane.qml")
            compare(sbComp.status, Component.Ready)
            const sb = sbComp.createObject(testRoot, { appController: spacesMock, width: 300, height: 640 })
            verify(sb !== null)

            const cvComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceWorkCanvas.qml")
            compare(cvComp.status, Component.Ready)
            const cv = cvComp.createObject(testRoot, { appController: spacesMock, width: 820, height: 640 })
            verify(cv !== null)

            try {
                waitForRendering(sb)
                waitForRendering(cv)

                // Cold launch: ONE quiet empty state in canvas (no Continue Working cards), Pinned + Other Spaces in sidebar!
                const emptyTitle = findChild(cv, "spacesEmptyStateTitle")
                verify(emptyTitle !== null && emptyTitle.visible)
                const otherHeader = findChild(sb, "spacesSectionOtherOrAll")
                verify(otherHeader !== null)
                compare(otherHeader.text, ClarityStrings.spacesOtherSpaces.toUpperCase())
                const pinnedStateBtn = findChild(sb, "spacePinnedStateBtn_space-coastal")
                verify(pinnedStateBtn !== null)
                compare(pinnedStateBtn.iconSource, ClarityIcons.actionPin)
                compare(pinnedStateBtn.active, true)

                // Activate Space Lens -> 4 scope chips (no `spaceScopeNeedsYou`), Needs you (1) band above This stage,
                // stage label omitted on rows while a specific stage is selected!
                spacesMock.activateSpaceLens("space-coastal")
                verify(findChild(sb, "spaceScopeNeedsYou") === null)
                const nyBand = findChild(sb, "spacesNeedsYouBand")
                const nyHeader = findChild(sb, "spacesNeedsYouBandHeader")
                const stageLbl = findChild(sb, "spaceStageDropdownLabel")
                const postMeta = findChild(sb, "spacePostRowMeta_post-doc")
                verify(nyBand !== null && nyBand.visible)
                compare(nyHeader.text, "NEEDS YOU (1)")
                compare(stageLbl.text, "THIS STAGE · EVALUATE SUBMISSIONS")
                verify(postMeta !== null)
                verify(postMeta.text.indexOf("Evaluate submissions") < 0)
                // Switching to `All stages` groups rows under authored stage headings!
                spacesMock.setSpaceStageId("")
                const stageHdr2 = findChild(sb, "spaceAllStagesGroupHeader_stage-2")
                verify(stageHdr2 !== null && stageHdr2.visible)
                compare(stageHdr2.text, "Evaluate submissions")

                // Review Mode: `Review · Pilot location proposals` + non-eliding `· 2 / 3` + collapsed 1-line parent strip!
                spacesMock.spaceReviewMode = true
                const revHdr = findChild(sb, "spacesReviewHeaderText")
                const revCnt = findChild(sb, "spacesReviewCounterText")
                const parentStrip = findChild(cv, "spaceReviewParentStrip")
                const parentLbl = findChild(cv, "spaceReviewParentStripLabel")
                const parentBody = findChild(cv, "spaceReviewParentExpandedBody")
                const parentToggle = findChild(cv, "spaceReviewParentStripToggle")
                verify(revHdr !== null && revCnt !== null && parentStrip !== null && parentLbl !== null && parentBody !== null && parentToggle !== null)
                compare(revHdr.text, "Review · Pilot location proposals")
                compare(revCnt.text, "· 2 / 3")
                compare(parentStrip.visible, true)
                compare(parentLbl.text, "Responding to: Pilot location proposals")
                compare(parentBody.visible, false)
                waitForRendering(cv)
                mouseClick(parentToggle)
                compare(parentBody.visible, true)
                compare(spacesMock.isReviewParentExpanded("post-callout"), true)
            } finally {
                sb.destroy()
                cv.destroy()
                spacesMock.destroy()
            }

            // 2. Activity Queue Reader: visible Back button + `Needs you · 2 / 3` + ONE button (`Next` -> `Done` on last item!)
            const qMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool experimentalSpacesEnabled: true
                    property string selectedNotificationId: "n2"
                    property var selectedNotification: ({
                        notificationId: "n2", title: "Budget review", body: "Ready",
                        actorName: "Maya Lin", actorAvatarMonogram: "ML", actorAvatarColorIndex: 1,
                        isRead: false, targetType: "browser", targetSpaceId: "s1", targetSpaceName: "Coastal Resilience",
                        targetRoomId: "room-1", targetMessageId: "msg-1",
                        hasInvitationAction: false
                    })
                    property var selectedActivityPoll: ({})
                    property int activityQueueIndex: 1
                    property int activityQueueTotal: 3
                    property bool activityQueueActive: true
                    property int nextCalls: 0
                    property int doneCalls: 0
                    property int clearCalls: 0
                    property var notifications: QtObject { property int unreadCount: 2; property int count: 3 }
                    function activityQueueNext() { nextCalls += 1 }
                    function activityQueueDone() { doneCalls += 1 }
                    function clearNotificationSelection() { clearCalls += 1 }
                }
            `, testRoot)
            const detComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/ActivityDetailPane.qml")
            const detPane = detComp.createObject(testRoot, { appController: qMock, width: 700, height: 500 })
            verify(detPane !== null)
            try {
                waitForRendering(detPane)
                const backBtn = findChild(detPane, "activityQueueBackBtn")
                const cntTxt = findChild(detPane, "activityQueueCounterText")
                const actBtn = findChild(detPane, "activityQueueNextBtn")
                const replyBtn = findChild(detPane, "activityDetailCommentDeepLinkBtn")
                const openSpaceBtn = findChild(detPane, "activityDetailOpenSpaceBtn")
                verify(backBtn !== null && cntTxt !== null && actBtn !== null && replyBtn !== null && openSpaceBtn !== null)
                verify(findChild(detPane, "activityQueueDoneBtn") === null)
                compare(replyBtn.text, ClarityStrings.timelineReply)
                compare(openSpaceBtn.variant, "secondary")
                compare(openSpaceBtn.active, true)
                compare(cntTxt.text, "Needs you · 2 / 3")
                compare(actBtn.text, ClarityStrings.activityQueueNext)
                actBtn.clicked()
                compare(qMock.nextCalls, 1)

                // Last item (`3 / 3`) switches button label to `Done` and calls `activityQueueDone()`!
                qMock.activityQueueIndex = 2
                compare(cntTxt.text, "Needs you · 3 / 3")
                compare(actBtn.text, ClarityStrings.activityQueueDone)
                actBtn.clicked()
                compare(qMock.doneCalls, 1)

                backBtn.clicked()
                compare(qMock.clearCalls, 1)
            } finally {
                detPane.destroy()
                qMock.destroy()
            }
        }

        function test_wp_m7_1e_round2_blockers_draft_isolation_poll_nulls_and_subject_first() {
            // 1. Blocker #5: SpaceDiscussionDrawer isolates composer drafts strictly per roomId!
            const discComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceDiscussionDrawer.qml")
            compare(discComp.status, Component.Ready)
            const disc = discComp.createObject(testRoot, {
                roomId: "room-resp-1",
                authState: "ready",
                width: 340,
                height: 500
            })
            verify(disc !== null)
            try {
                waitForRendering(disc)
                const input = findChild(disc, "spaceDiscussionInput")
                verify(input !== null)
                input.text = "Draft for Response 1"
                disc.roomId = "room-resp-2"
                compare(input.text, "")
                input.text = "Draft for Response 2"
                disc.roomId = "room-resp-1"
                compare(input.text, "Draft for Response 1")
                disc.roomId = "room-resp-2"
                compare(input.text, "Draft for Response 2")
                disc.authState = "signed_out"
                compare(input.text, "")
            } finally {
                disc.destroy()
            }

            // 2. Blocker #3 + V2: Group `· N new` uses `unreadCount` (hidden when 0) & invitation leads with Space name!
            const feedMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string selectedNotificationId: ""
                    property var notifications: QtObject {
                        property string filter: "all"
                        property string searchQuery: ""
                        property bool earlierMode: false
                        property int unreadCount: 1
                        property int count: 2
                        property int distinctSpaceCount: 2
                        property bool loading: false
                        property bool loadFailed: false
                        property var earlierEntries: []
                        property var briefingEntries: [
                            {
                                entryType: "group",
                                groupId: "g-zero",
                                targetTitle: "Evaluation criteria",
                                targetSpaceName: "Coastal Resilience",
                                totalCount: 3,
                                unreadCount: 0,
                                isRead: true,
                                isExpanded: false,
                                timestampText: "2m ago",
                                reasonKind: "reply",
                                reasonActor: "Maya Lin",
                                reasonExcerpt: "Looks good",
                                actorAvatars: [
                                    { name: "Maya Lin", mxc: "", monogram: "ML", colorIndex: 1 },
                                    { name: "Liam Patel", mxc: "", monogram: "LP", colorIndex: 2 }
                                ],
                                overflowActorCount: 0,
                                primaryItemId: "n1",
                                itemIds: ["n1", "n2", "n3"],
                                children: []
                            },
                            {
                                entryType: "item",
                                notificationId: "inv-1",
                                kind: "invitation_received",
                                title: "Sofia Morales invited you to Community Energy Grid",
                                body: "Join our microgrid working group.",
                                actorName: "Sofia Morales",
                                actorAvatarMonogram: "SM",
                                actorAvatarColorIndex: 4,
                                targetSpaceId: "space-energy",
                                targetSpaceName: "Community Energy Grid",
                                hasInvitationAction: true,
                                invitationRequestId: "req-1",
                                invitationSpaceId: "space-energy",
                                invitationAcceptEvent: "ACCEPT",
                                invitationRejectEvent: "REJECT",
                                isRead: false,
                                timestampText: "5m ago"
                            }
                        ]
                    }
                    function selectNotification(id) { selectedNotificationId = id }
                }
            `, testRoot)
            const nfComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/NotificationsFeedPane.qml")
            const nf = nfComp.createObject(testRoot, { appController: feedMock, width: 320, height: 520 })
            verify(nf !== null)
            try {
                waitForRendering(nf)
                tryVerify(() => findChild(nf, "activityGroupCount_g-zero") !== null, 1000)
                const grpCnt = findChild(nf, "activityGroupCount_g-zero")
                compare(grpCnt.visible, false)
                const invTitle = findChild(nf, "activityItemTitle_inv-1")
                verify(invTitle !== null)
                compare(invTitle.text, "Community Energy Grid")
            } finally {
                nf.destroy()
                feedMock.destroy()
            }

            // 3. Opus #9 (null-safe poll results) + V4 (real 1-2 poll hint) + Review 0/0 counter!
            const nullPollMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: "space-coastal"
                    property bool spacesSwitcherOpen: false
                    property string spaceScope: "all"
                    property string activeSpaceStageId: "stage-2"
                    property var spaceVisibleStages: [{ id: "stage-2", name: "Evaluate", is_current: true }]
                    property bool spaceReviewMode: true
                    property bool spaceOutlineVisible: false
                    property bool spaceDiscussionVisible: false
                    property bool hasDockedMemo: false
                    property var activePostResponses: []
                    property int activeResponseIndex: -1
                    property var spaceNeedsYouItems: [{
                        id: "p-range",
                        title: "Choose a pilot location",
                        content_kind: "poll",
                        needs_you_is_open_poll: true,
                        needs_you_new_count: 2,
                        poll: { status: "open", allows_multiple: true, min_choices: 1, max_choices: 2, my_votes: [] }
                    }]
                    property var spaceWorkingListPosts: []
                    property var activePostDetail: ({
                        id: "p-range",
                        title: "Choose a pilot location",
                        content_kind: "poll",
                        poll: {
                            question: "Pick districts",
                            status: "open",
                            allows_multiple: true,
                            min_choices: 1,
                            max_choices: 2,
                            results_visibility: "visible",
                            total_votes: null,
                            my_votes: [],
                            options: [
                                { id: "o1", value: "Rotterdam", votes: 7, percentage: null },
                                { id: "o2", value: "Zeeland", votes: null, percentage: 50 }
                            ]
                        }
                    })
                    property var activeResponseDetail: activePostDetail
                    function shouldShowPollResults(a, b, c) { return c }
                    function shouldShowPollTotal(a, b, c) { return c }
                    function evaluatePollSelection(minC, maxC, multi, sel) {
                        return { canSubmit: sel >= minC, effectiveMin: minC, effectiveMax: maxC, hintKind: "range" }
                    }
                    function isReviewParentExpanded(cid) { return false }
                }
            `, testRoot)
            const sbComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacesSidebarPane.qml")
            const sb = sbComp.createObject(testRoot, { appController: nullPollMock, width: 300, height: 500 })
            const cvComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceWorkCanvas.qml")
            const cv = cvComp.createObject(testRoot, { appController: nullPollMock, width: 760, height: 560 })
            verify(sb !== null && cv !== null)
            try {
                waitForRendering(sb)
                waitForRendering(cv)
                // Review counter with 0 responses says `· 0 / 0`, NEVER `· 1 / 1`!
                const revCnt = findChild(sb, "spacesReviewCounterText")
                verify(revCnt !== null)
                compare(revCnt.text, "· 0 / 0")
                // Switch out of Review Mode to verify V4 real poll choice hint (`Choose 1–2`) & no leading dot on `2 new`!
                nullPollMock.spaceReviewMode = false
                const nySub = findChild(sb, "spaceNeedsYouSub_p-range")
                const nyCnt = findChild(sb, "spaceNeedsYouCount_p-range")
                verify(nySub !== null && nyCnt !== null)
                compare(nySub.text, "Choose 1\u20132")
                compare(nyCnt.text, "2 new")
                // Opus #9: null percentage / null votes NEVER render `"0% (7)"` or `"50% (null)"`!
                const r1 = findChild(cv, "spacePollOptionResult_o1")
                const r2 = findChild(cv, "spacePollOptionResult_o2")
                verify(r1 !== null && r2 !== null)
                compare(r1.text, "(7)")
                compare(r2.text, "50%")
            } finally {
                cv.destroy()
                sb.destroy()
                nullPollMock.destroy()
            }
        }

        function test_wp_m7_2b_composer_reactions_watch_search_apply_and_forum() {
            // 1. SpacePostComposerDialog: all 8 kinds, failed error banner, Retry publish, disabled while publishing
            const compMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool postComposerOpen: true
                    property bool postComposerIsEdit: false
                    property bool postComposerPublishing: false
                    property bool postComposerDraftSaved: true
                    property string postComposerError: "Network timeout while publishing"
                    property string forumId: "forum-platform"
                    property var postComposerDraft: ({
                        id: "draft-1",
                        space_id: "space-coastal",
                        parent_id: "space-coastal",
                        parent_is_post: false,
                        kind: "memo",
                        title: "Q3 Tidal Notes",
                        tagline: "Draft summary",
                        description: "Baseline notes",
                        notify_members: true,
                        publish_state: "failed",
                        last_error: "Network timeout while publishing"
                    })
                    property int savedCalls: 0
                    property int publishCalls: 0
                    property int discardCalls: 0
                    function savePostComposerDraft(f) { savedCalls += 1 }
                    function publishPostComposerDraft(f) { publishCalls += 1 }
                    function discardPostDraft(id) { discardCalls += 1 }
                    function closePostComposer() { postComposerOpen = false }
                }
            `, testRoot)
            const compDlgComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacePostComposerDialog.qml")
            compare(compDlgComp.status, Component.Ready)
            const compDlg = compDlgComp.createObject(testRoot, { appController: compMock, width: 820, height: 640 })
            verify(compDlg !== null)
            try {
                waitForRendering(compDlg)
                verify(findChild(compDlg, "spaceComposerKind_office_drawing") !== null)
                const errBanner = findChild(compDlg, "spacePostComposerErrorBanner")
                const pubBtn = findChild(compDlg, "spacePostComposerPublishBtn")
                const titleField = findChild(compDlg, "spacePostComposerTitleInput")
                verify(errBanner !== null && errBanner.visible)
                compare(pubBtn.text, ClarityStrings.spacesDraftRetryPublish)
                compare(titleField.enabled, true)
                // While publishing, all inputs and Publish button MUST be disabled!
                compMock.postComposerPublishing = true
                compare(titleField.enabled, false)
                compare(pubBtn.enabled, false)
                compare(pubBtn.text, ClarityStrings.spacesDraftPublishing)
            } finally {
                compDlg.destroy()
                compMock.destroy()
            }

            // 2. SpaceApplyDialog: required validation + VERBATIM trailing-space question key & exact sort_order!
            const applyMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool spaceApplyDialogOpen: true
                    property string spaceApplySpaceId: "space-watershed"
                    property string spaceApplySpaceName: "Watershed Fellowship"
                    property bool spaceApplySubmitting: false
                    property string spaceApplyError: ""
                    property var spaceApplyForm: ({
                        description: "Share your watershed background.",
                        message_max_length: 400,
                        questions: [
                            { question: "Which basin do you monitor? ", explanation: "Include district.", required: true, max_length: 120, sort_order: 1.5 }
                        ]
                    })
                    property var submittedAnswers: []
                    function submitSpaceApplication(sid, answers) { submittedAnswers = answers }
                    function closeSpaceApplyDialog() { spaceApplyDialogOpen = false }
                }
            `, testRoot)
            const applyComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceApplyDialog.qml")
            compare(applyComp.status, Component.Ready)
            const applyDlg = applyComp.createObject(testRoot, { appController: applyMock, width: 780, height: 600 })
            verify(applyDlg !== null)
            try {
                waitForRendering(applyDlg)
                const submitBtn = findChild(applyDlg, "spaceApplySubmitBtn")
                const ans0 = findChild(applyDlg, "spaceApplyAnswerInput_0")
                verify(submitBtn !== null && ans0 !== null)
                compare(submitBtn.enabled, false) // required empty -> disabled
                ans0.text = "North Basin"
                compare(submitBtn.enabled, true)
                mouseClick(submitBtn)
                compare(applyMock.submittedAnswers.length, 1)
                // Verbatim trailing space MUST NOT be trimmed!
                compare(applyMock.submittedAnswers[0].question, "Which basin do you monitor? ")
                compare(applyMock.submittedAnswers[0].sort_order, 1.5)
            } finally {
                applyDlg.destroy()
                applyMock.destroy()
            }

            // 3. SpaceSearchDialog: scope chips, category chips, categorized hits, hit activation
            const searchMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool spaceSearchOpen: true
                    property string activeSpaceLensId: "space-coastal"
                    property string activeSpaceStageId: "stage-2"
                    property var activeSpaceDetail: ({ summary: { display_name: "Coastal Resilience" } })
                    property string spaceSearchQuery: "pilot"
                    property string spaceSearchScope: "space"
                    property string spaceSearchCategory: ""
                    property bool spaceSearchLoading: false
                    property bool spaceSearchHasMore: false
                    property var spaceSearchBuckets: [
                        { category: "CONTRIBUTIONS", total: 1, hits: [{ id: "post-1", entity_type: "callout", title: "Pilot location proposals", space_title: "Coastal Resilience", snippet: "Site proposals" }] }
                    ]
                    property string openedHitId: ""
                    function runSpaceSearch(t, s, c, m) {}
                    function openSpaceSearchHit(h) { openedHitId = h.id }
                    function closeSpaceSearch() { spaceSearchOpen = false }
                }
            `, testRoot)
            const searchComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceSearchDialog.qml")
            compare(searchComp.status, Component.Ready)
            const searchDlg = searchComp.createObject(testRoot, { appController: searchMock, width: 820, height: 640 })
            verify(searchDlg !== null)
            try {
                waitForRendering(searchDlg)
                verify(findChild(searchDlg, "spaceSearchScope_space") !== null)
                verify(findChild(searchDlg, "spaceSearchScope_stage") !== null)
                verify(findChild(searchDlg, "spaceSearchScope_all") !== null)
                const hitRow = findChild(searchDlg, "spaceSearchHit_post-1")
                verify(hitRow !== null && hitRow.visible)
                mouseClick(hitRow)
                compare(searchMock.openedHitId, "post-1")
            } finally {
                searchDlg.destroy()
                searchMock.destroy()
            }

            // 4. Reactions bar, Watch toggle, "Write a comment…" placeholder, Drafts band & Forum sidebar
            const discComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceDiscussionDrawer.qml")
            compare(discComp.status, Component.Ready)
            let watchToggles = 0
            const disc = discComp.createObject(testRoot, {
                width: 320, height: 480,
                roomId: "room-comments-1",
                watchVisible: true,
                isWatched: false,
                onToggleWatch: function() { watchToggles += 1; disc.isWatched = !disc.isWatched }
            })
            verify(disc !== null)
            try {
                waitForRendering(disc)
                const watchBtn = findChild(disc, "spaceDiscussionWatchBtn")
                const discInput = findChild(disc, "spaceDiscussionInput")
                verify(watchBtn !== null && watchBtn.visible && discInput !== null)
                compare(discInput.placeholderText, ClarityStrings.spacesWriteCommentPlaceholder)
                compare(watchBtn.text, ClarityStrings.spacesRoomWatch)
                watchBtn.clicked()
                compare(watchToggles, 1)
                compare(watchBtn.text, ClarityStrings.spacesRoomWatching)
            } finally {
                disc.destroy()
            }
        }

        function test_wp_m7_2b_round2_blockers_edit_preserve_search_typing_tooltip_and_apply() {
            // 1. Blocker #3 (QML): Failed Edit Post preserves user's typed title/body (NEVER reloads old draft!)
            const editMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    signal postComposerChanged()
                    property bool postComposerOpen: true
                    property bool postComposerIsEdit: true
                    property bool postComposerPublishing: false
                    property bool postComposerDraftSaved: false
                    property string postComposerError: ""
                    property string forumId: ""
                    property var postComposerDraft: ({
                        id: "post-1",
                        kind: "text",
                        title: "Original title",
                        tagline: "Original tagline",
                        description: "Original body"
                    })
                    function submitEditPost(f) {}
                    function closePostComposer() { postComposerOpen = false }
                }
            `, testRoot)
            const compComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacePostComposerDialog.qml")
            const compDlg = compComp.createObject(testRoot, { appController: editMock, width: 820, height: 640 })
            verify(compDlg !== null)
            try {
                waitForRendering(compDlg)
                const titleInput = findChild(compDlg, "spacePostComposerTitleInput")
                verify(titleInput !== null)
                compare(titleInput.text, "Original title")
                titleInput.text = "My unsaved edit"
                // Simulate save start (disabled -> loses focus) then failure -> signal fires!
                editMock.postComposerPublishing = true
                editMock.postComposerChanged()
                editMock.postComposerPublishing = false
                editMock.postComposerError = "Server temporarily unavailable"
                editMock.postComposerChanged()
                compare(titleInput.text, "My unsaved edit")
            } finally {
                compDlg.destroy()
                editMock.destroy()
            }

            // 1b. Brand-new composer first autosave (`""` -> UUID) MUST NOT clobber in-flight typing!
            const autoMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    signal postComposerChanged()
                    property bool postComposerOpen: true
                    property bool postComposerIsEdit: false
                    property bool postComposerPublishing: false
                    property bool postComposerDraftSaved: false
                    property string postComposerError: ""
                    property string forumId: ""
                    property var postComposerDraft: ({
                        id: "",
                        kind: "text",
                        title: "",
                        tagline: "",
                        description: ""
                    })
                    function savePostComposerDraft(f) {}
                    function closePostComposer() { postComposerOpen = false }
                }
            `, testRoot)
            const autoDlg = compComp.createObject(testRoot, { appController: autoMock, width: 820, height: 640 })
            verify(autoDlg !== null)
            try {
                waitForRendering(autoDlg)
                const autoTitle = findChild(autoDlg, "spacePostComposerTitleInput")
                verify(autoTitle !== null)
                autoTitle.text = "Fresh typing in flight"
                // Simulate first autosave assigning a new UUID with an older title snapshot
                autoMock.postComposerDraft = {
                    id: "draft-autosaved-1",
                    kind: "text",
                    title: "Fresh",
                    tagline: "",
                    description: ""
                }
                autoMock.postComposerDraftSaved = true
                autoMock.postComposerChanged()
                compare(autoTitle.text, "Fresh typing in flight")
            } finally {
                autoDlg.destroy()
                autoMock.destroy()
            }

            // 2. Blocker #4: SpaceSearchDialog NEVER overwrites user typing / trailing space on `spaceSearchChanged`!
            const sMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    signal spaceSearchChanged()
                    property bool spaceSearchOpen: true
                    property string activeSpaceLensId: "space-coastal"
                    property string activeSpaceStageId: ""
                    property var activeSpaceDetail: ({ summary: { display_name: "Coastal Resilience" } })
                    property string spaceSearchQuery: ""
                    property string spaceSearchScope: "space"
                    property string spaceSearchCategory: ""
                    property bool spaceSearchLoading: false
                    property bool spaceSearchHasMore: false
                    property bool spaceSearchHasSearched: false
                    property string spaceSearchError: ""
                    property var spaceSearchBuckets: []
                    function runSpaceSearch(t, s, c, m) {}
                    function closeSpaceSearch() { spaceSearchOpen = false }
                }
            `, testRoot)
            const sComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceSearchDialog.qml")
            const sDlg = sComp.createObject(testRoot, { appController: sMock, width: 820, height: 640 })
            verify(sDlg !== null)
            try {
                waitForRendering(sDlg)
                const input = findChild(sDlg, "spaceSearchInput")
                const emptyTxt = findChild(sDlg, "spaceSearchEmptyText")
                verify(input !== null && emptyTxt !== null)
                // Before first search, "No matching results" MUST stay hidden!
                compare(emptyTxt.visible, false)
                input.text = "pilot "
                // Controller emits trimmed query on debounce/result arrival -> input MUST keep trailing space!
                sMock.spaceSearchQuery = "pilot"
                sMock.spaceSearchHasSearched = true
                sMock.spaceSearchChanged()
                compare(input.text, "pilot ")
                compare(emptyTxt.visible, true)
                // Error banner hides "No matching results"
                sMock.spaceSearchError = "Search unavailable"
                sMock.spaceSearchChanged()
                compare(emptyTxt.visible, false)
                verify(findChild(sDlg, "spaceSearchErrorBanner").visible)
            } finally {
                sDlg.destroy()
                sMock.destroy()
            }

            // 3. Blocker #5: Server-supplied Space names render in explicit `Text.PlainText` ToolTips
            // so HTML tags stay inert AND ampersands (`&`) are NOT corrupted into `&amp;`!
            const ttMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: "space-xss"
                    property bool spacesSwitcherOpen: false
                    property bool forumActive: false
                    property bool forumAvailable: false
                    property bool spaceReviewMode: false
                    property bool spaceOutlineVisible: false
                    property string spaceScope: "all"
                    property string activeSpaceStageId: ""
                    property var spaceVisibleStages: []
                    property var activeSpaceDetail: ({ summary: { id: "space-xss", display_name: "<img src=x> Coastal & Bay" }, can: { create_post: true } })
                    property var mySpaces: []
                    property var pinnedSpaces: []
                    property var otherSpaces: []
                    property var continueWorkingItems: []
                    property var spaceNeedsYouItems: []
                    property var spaceWorkingListPosts: []
                    property var spaceDrafts: []
                    property var activePostResponses: []
                    property var activePostDetail: ({})
                    property bool spacePostsHasNextPage: false
                }
            `, testRoot)
            const sbComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacesSidebarPane.qml")
            const sb = sbComp.createObject(testRoot, { appController: ttMock, width: 300, height: 500 })
            verify(sb !== null)
            try {
                waitForRendering(sb)
                const searchTip = findChild(sb, "spacesLensSearchToolTip")
                const closeTip = findChild(sb, "spacesCloseSwitcherToolTip")
                verify(searchTip !== null && closeTip !== null)
                compare(searchTip.contentItem.textFormat, Text.PlainText)
                compare(closeTip.contentItem.textFormat, Text.PlainText)
                compare(closeTip.text, "<img src=x> Coastal & Bay")
                verify(searchTip.text.indexOf("<img src=x> Coastal & Bay") >= 0)
                verify(searchTip.text.indexOf("&amp;") < 0)
                verify(closeTip.text.indexOf("&amp;") < 0)
            } finally {
                sb.destroy()
                ttMock.destroy()
            }

            // 4. ui-qa Blocker #1 + Unicode code points: required placeholder NOT "(optional)", red `*`, emoji code-point count!
            const aMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool spaceApplyDialogOpen: true
                    property string spaceApplySpaceId: "space-ws"
                    property string spaceApplySpaceName: "Watershed"
                    property bool spaceApplySubmitting: false
                    property string spaceApplyError: ""
                    property var spaceApplyForm: ({
                        description: "Apply",
                        questions: [
                            { question: "Required question? ", required: true, max_length: 2, sort_order: 1.0 },
                            { question: "Optional note", required: false, max_length: 100, sort_order: 2.0 }
                        ]
                    })
                    function submitSpaceApplication(sid, answers) {}
                    function closeSpaceApplyDialog() { spaceApplyDialogOpen = false }
                }
            `, testRoot)
            const aComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceApplyDialog.qml")
            const aDlg = aComp.createObject(testRoot, { appController: aMock, width: 780, height: 600 })
            verify(aDlg !== null)
            try {
                waitForRendering(aDlg)
                const reqInput = findChild(aDlg, "spaceApplyAnswerInput_0")
                const optInput = findChild(aDlg, "spaceApplyAnswerInput_1")
                const star0 = findChild(aDlg, "spaceApplyRequiredStar_0")
                const counter0 = findChild(aDlg, "spaceApplyCounter_0")
                const submitBtn = findChild(aDlg, "spaceApplySubmitBtn")
                verify(reqInput !== null && optInput !== null && star0 !== null && counter0 !== null && submitBtn !== null)
                verify(reqInput.placeholderText.toLowerCase().indexOf("optional") < 0)
                compare(optInput.placeholderText, ClarityStrings.spacesApplyMessagePlaceholder)
                compare(star0.visible, true)
                // Two surrogate-pair emoji ("🌊🌊") = 2 Unicode code points (fits max_length: 2!), NOT 4 UTF-16 code units!
                reqInput.text = "\uD83C\uDF0A\uD83C\uDF0A"
                compare(counter0.text, "2 / 2")
                compare(submitBtn.enabled, true)
            } finally {
                aDlg.destroy()
                aMock.destroy()
            }
        }

        function test_multi_quote_append_and_spellcheck_right_click_suggestions() {
            // 1. Multi-quote append at bottom in SpaceDiscussionDrawer (`applyQuotePrefill`)
            const discComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpaceDiscussionDrawer.qml")
            compare(discComp.status, Component.Ready)
            const disc = discComp.createObject(testRoot, {
                roomId: "room-quote-append-1",
                authState: "ready",
                width: 360,
                height: 520
            })
            verify(disc !== null)
            try {
                waitForRendering(disc)
                const dInput = findChild(disc, "spaceDiscussionInput")
                const dSpell = findChild(disc, "spaceDiscussionSpellCheck")
                verify(dInput !== null && dSpell !== null)

                disc.applyQuotePrefill("> quote 1\n\n")
                compare(dInput.text, "> quote 1\n\n")
                compare(dInput.cursorPosition, dInput.text.length)

                dInput.text = dInput.text + "My reply"
                disc.applyQuotePrefill("> quote 2\n\n")
                compare(dInput.text, "> quote 1\n\nMy reply\n\n> quote 2\n\n")
                compare(dInput.cursorPosition, dInput.text.length)

                // Single trailing newline normalizes cleanly to `\n\n` (never triple newline)
                dInput.text = "> quote 1\n\nMy reply\n"
                disc.applyQuotePrefill("> quote 2\n\n")
                compare(dInput.text, "> quote 1\n\nMy reply\n\n> quote 2\n\n")
                compare(dInput.cursorPosition, dInput.text.length)
            } finally {
                disc.destroy()
            }

            // 2. OS Spellcheck attachment + right-click suggestions & dictionary replacement on ComposerBar
            const barComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Timeline/ComposerBar.qml")
            compare(barComp.status, Component.Ready)
            const bar = barComp.createObject(testRoot, { width: 640, height: 120 })
            verify(bar !== null)
            try {
                waitForRendering(bar)
                const area = findChild(bar, "composerTextArea")
                const spell = findChild(bar, "composerSpellCheck")
                verify(area !== null && spell !== null)

                if (spell.available) {
                    spell.persistAddedWords = false
                    area.text = "Check speling here"
                    const opened = spell.openMenuAtPosition(8, 24, 12)
                    compare(opened, true)
                    compare(spell.activeWord, "speling")
                    verify(spell.activeSuggestions.length > 0 && spell.activeSuggestions.length <= 5)
                    verify(spell.activeSuggestions.indexOf("spelling") >= 0)

                    compare(spell.applySuggestion("spelling"), true)
                    compare(area.text, "Check spelling here")
                    compare(area.cursorPosition, 14)

                    // Adding a custom word clears misspelling in-session without polluting host wordlist
                    area.text = "Check xyzqmlspellword here"
                    compare(spell.openMenuAtPosition(8, 24, 12), true)
                    compare(spell.activeWord, "xyzqmlspellword")
                    compare(spell.attachment.addToDictionary("xyzqmlspellword", false), true)
                    compare(spell.openMenuAtPosition(8, 24, 12), false)
                }
            } finally {
                bar.destroy()
            }
        }

        function test_spaces_switcher_virtualizes_500_plus_spaces() {
            const manyOther = []
            for (let i = 0; i < 520; ++i) {
                manyOther.push({
                    id: "space-bulk-" + i,
                    display_name: "Space " + i,
                    avatar_monogram: "S" + (i % 10),
                    avatar_color_index: i % 6,
                    current_stage_name: "Explore",
                    member_count: 12
                })
            }
            const bulkMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: ""
                    property bool spacesSwitcherOpen: true
                    property bool forumActive: false
                    property bool forumAvailable: true
                    property bool spaceReviewMode: false
                    property bool spaceOutlineVisible: false
                    property string spaceScope: "all"
                    property string activeSpaceStageId: ""
                    property var spaceVisibleStages: []
                    property var activeSpaceDetail: ({})
                    property var mySpaces: []
                    property var pinnedSpaces: [
                        { id: "space-pin-1", display_name: "Pinned Hub", avatar_monogram: "PH", avatar_color_index: 1, current_stage_name: "Active" }
                    ]
                    property var otherSpaces: []
                    property var continueWorkingItems: [
                        { id: "cw-1", title: "Draft brief", space_title: "Pinned Hub", is_local_draft: true, publish_state: "draft" }
                    ]
                    property var spaceNeedsYouItems: []
                    property var spaceWorkingListPosts: []
                    property var spaceDrafts: []
                    property var activePostResponses: []
                    property var activePostDetail: ({})
                    property bool spacePostsHasNextPage: false
                }
            `, testRoot)
            bulkMock.otherSpaces = manyOther
            bulkMock.mySpaces = bulkMock.pinnedSpaces.concat(manyOther)

            const sbComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Spaces/SpacesSidebarPane.qml")
            compare(sbComp.status, Component.Ready)
            const sb = sbComp.createObject(testRoot, { appController: bulkMock, width: 300, height: 600 })
            verify(sb !== null)
            try {
                waitForRendering(sb)
                const listView = findChild(sb, "spacesSwitcherList")
                verify(listView !== null)
                verify(listView.count > 520)
                // Virtualization invariant: top rows exist, far-offscreen rows (e.g. #500) are NOT eagerly instantiated!
                verify(findChild(sb, "spacesSectionContinueWorking") !== null)
                verify(findChild(sb, "spacesSectionPinned") !== null)
                verify(findChild(sb, "spacePinnedRow_space-pin-1") !== null)
                verify(findChild(sb, "spacesSectionOtherOrAll") !== null)
                verify(findChild(sb, "spaceSwitcherRow_space-bulk-0") !== null)
                verify(findChild(sb, "spaceSwitcherRow_space-bulk-500") === null)

                // Scrolling to the end materializes the tail Space & Platform Forum entry cleanly
                listView.positionViewAtEnd()
                waitForRendering(sb)
                verify(findChild(sb, "spacesForumEntryRow") !== null)

                // Switching into an active Space Lens empties the virtualized Switcher entries
                bulkMock.activeSpaceLensId = "space-pin-1"
                bulkMock.spacesSwitcherOpen = false
                waitForRendering(sb)
                compare(listView.count, 0)
            } finally {
                sb.destroy()
                bulkMock.destroy()
            }

            // Space header `‹` (`spacesClearLensBtn`) performs true exit (`clearSpaceLens`),
            // while rail click (`onSpacesRailClicked`) keeps sidebar-only Switcher peek!
            const exitMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string activeSpaceLensId: "space-coastal"
                    property bool spacesSwitcherOpen: false
                    property bool forumActive: false
                    property bool forumAvailable: false
                    property bool spaceReviewMode: false
                    property bool spaceOutlineVisible: false
                    property string spaceScope: "all"
                    property string activeSpaceStageId: ""
                    property var spaceVisibleStages: []
                    property var activeSpaceDetail: ({ summary: { id: "space-coastal", display_name: "Coastal Resilience" } })
                    property var mySpaces: [{ id: "space-coastal", display_name: "Coastal Resilience" }]
                    property var pinnedSpaces: []
                    property var otherSpaces: [{ id: "space-coastal", display_name: "Coastal Resilience" }]
                    property var continueWorkingItems: []
                    property var spaceNeedsYouItems: []
                    property var spaceWorkingListPosts: []
                    property var spaceDrafts: []
                    property var activePostResponses: []
                    property var activePostDetail: ({})
                    property bool spacePostsHasNextPage: false
                    property int clearLensCalls: 0
                    property int openSwitcherCalls: 0
                    function clearSpaceLens() {
                        clearLensCalls += 1
                        activeSpaceLensId = ""
                        spacesSwitcherOpen = true
                    }
                    function openSpacesSidebarSwitcher() {
                        openSwitcherCalls += 1
                        spacesSwitcherOpen = true
                    }
                }
            `, testRoot)
            const sbExit = sbComp.createObject(testRoot, { appController: exitMock, width: 300, height: 500 })
            verify(sbExit !== null)
            try {
                waitForRendering(sbExit)
                const backBtn = findChild(sbExit, "spacesClearLensBtn")
                verify(backBtn !== null && backBtn.visible)
                backBtn.clicked()
                compare(exitMock.clearLensCalls, 1)
                compare(exitMock.openSwitcherCalls, 0)
                compare(exitMock.activeSpaceLensId, "")
                compare(exitMock.spacesSwitcherOpen, true)
            } finally {
                sbExit.destroy()
                exitMock.destroy()
            }
        }

        function test_experimental_spaces_ui_gate_and_long_press_folder_drag() {
            // 1. SettingsDialog renders Experimental section + badge + Enable Spaces toggle (default OFF)
            const settingsMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string serverUrl: "https://alkem.io"
                    property bool isConnected: true
                    property var preferences: ({
                        appearance: "system",
                        sendKey: "enter",
                        showLinkPreviews: true,
                        showArchivedChats: false,
                        closeToTray: true,
                        launchAtLogin: false,
                        experimentalSpacesEnabled: false
                    })
                    property string lastPrefKey: ""
                    property var lastPrefVal: null
                    function updatePreference(k, v) {
                        lastPrefKey = k
                        lastPrefVal = v
                        const next = Object.assign({}, preferences)
                        next[k] = v
                        preferences = next
                    }
                }
            `, testRoot)
            const settingsComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Settings/SettingsDialog.qml")
            compare(settingsComp.status, Component.Ready)
            const settingsDlg = settingsComp.createObject(testRoot, { appController: settingsMock })
            verify(settingsDlg !== null)
            try {
                const expHeader = findChild(settingsDlg, "settingsExperimentalHeader")
                const expBadge = findChild(settingsDlg, "settingsExperimentalBadge")
                const expToggle = findChild(settingsDlg, "settingsExperimentalSpacesToggle")
                const expNote = findChild(settingsDlg, "settingsExperimentalSpacesNote")
                verify(expHeader !== null && expBadge !== null && expToggle !== null && expNote !== null)
                compare(expHeader.text, ClarityStrings.settingsExperimentalHeader)
                compare(expNote.text, ClarityStrings.settingsExperimentalSpacesNote)
                compare(expToggle.checked, false)
                expToggle.toggledValue(true)
                compare(settingsMock.lastPrefKey, "experimentalSpacesEnabled")
                compare(settingsMock.lastPrefVal, true)
                compare(expToggle.checked, true)
            } finally {
                settingsDlg.destroy()
                settingsMock.destroy()
            }

            // 2. ActivityDetailPane "Open in <Space>" opens browser URL externally when Spaces is disabled!
            const actMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool experimentalSpacesEnabled: false
                    property string selectedNotificationId: "notif-space-1"
                    property var notifications: QtObject {
                        property int unreadCount: 1
                        property int needsYouCount: 1
                    }
                    property bool activityQueueActive: false
                    property int activityQueueIndex: -1
                    property int activityQueueTotal: 0
                    property var selectedNotification: ({
                        notificationId: "notif-space-1",
                        title: "Q3 hydrology benchmark",
                        body: "New post in Coastal Resilience",
                        actorName: "Maya Lin",
                        actorAvatarMonogram: "ML",
                        actorAvatarColorIndex: 1,
                        isRead: false,
                        targetType: "none",
                        targetSpaceId: "space-coastal",
                        targetSpaceName: "Coastal Resilience",
                        targetPostId: "post-1",
                        effectiveUrl: "https://alkem.io/coastal/posts/post-1"
                    })
                    property string openedExternalUrl: ""
                    property string markedReadId: ""
                    property int openSpaceCalls: 0
                    function openExternalUrl(u) { openedExternalUrl = u }
                    function markNotificationRead(id) { markedReadId = id }
                    function openSpaceFromNotification(s, p, n) { openSpaceCalls += 1 }
                }
            `, testRoot)
            const detailComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/ActivityDetailPane.qml")
            compare(detailComp.status, Component.Ready)
            const detail = detailComp.createObject(testRoot, { appController: actMock, width: 760, height: 600 })
            verify(detail !== null)
            try {
                waitForRendering(detail)
                const openBtn = findChild(detail, "activityDetailOpenSpaceBtn")
                verify(openBtn !== null && openBtn.visible)
                compare(openBtn.iconSource, ClarityIcons.messageExternalLink)
                openBtn.clicked()
                compare(actMock.openedExternalUrl, "https://alkem.io/coastal/posts/post-1")
                compare(actMock.markedReadId, "notif-space-1")
                compare(actMock.openSpaceCalls, 0)

                // When enabled, switches icon to navSpaces and opens natively!
                actMock.experimentalSpacesEnabled = true
                compare(openBtn.iconSource, ClarityIcons.navSpaces)
                openBtn.clicked()
                compare(actMock.openSpaceCalls, 1)
            } finally {
                detail.destroy()
                actMock.destroy()
            }

            // 3. Long-mouse-press + drag reorder on a BUILT-IN folder ("Groups" before "Unread") in FolderStrip!
            const folderMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property string selectedFolderId: "all"
                    property string lastSelectedFolderId: ""
                    property var lastReorderedIds: []
                    property var folders: [
                        { folderId: "all", kind: "all", title: "All", iconEmoji: "", isCustom: false, showsUnreadCount: false, unreadChatCount: 0, mutedUnreadChatCount: 0 },
                        { folderId: "unread", kind: "unread", title: "Unread", iconEmoji: "", isCustom: false, showsUnreadCount: true, unreadChatCount: 2, mutedUnreadChatCount: 0 },
                        { folderId: "people", kind: "people", title: "People", iconEmoji: "", isCustom: false, showsUnreadCount: true, unreadChatCount: 1, mutedUnreadChatCount: 0 },
                        { folderId: "groups", kind: "groups", title: "Groups", iconEmoji: "", isCustom: false, showsUnreadCount: true, unreadChatCount: 3, mutedUnreadChatCount: 0 },
                        { folderId: "custom-1", kind: "custom", title: "Ops", iconEmoji: "🧭", isCustom: true, showsUnreadCount: true, unreadChatCount: 0, mutedUnreadChatCount: 0 }
                    ]
                    function selectFolder(id) {
                        lastSelectedFolderId = id
                        selectedFolderId = id
                    }
                    function reorderChatFolders(ids) {
                        lastReorderedIds = ids
                    }
                }
            `, testRoot)
            const stripComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Sidebar/FolderStrip.qml")
            compare(stripComp.status, Component.Ready)
            const strip = stripComp.createObject(testRoot, { appController: folderMock, width: 420, height: 34, z: 100 })
            verify(strip !== null)
            try {
                waitForRendering(strip)
                const groupsChip = findChild(strip, "folderChip_groups")
                const groupsMouse = findChild(strip, "folderChipMouse_groups")
                const unreadChip = findChild(strip, "folderChip_unread")
                const peopleMouse = findChild(strip, "folderChipMouse_people")
                const flick = findChild(strip, "folderStripFlickable")
                const dropBar = findChild(strip, "folderStripDropIndicator")
                verify(groupsChip !== null && groupsMouse !== null && unreadChip !== null &&
                       peopleMouse !== null && flick !== null && dropBar !== null)

                // Long-mouse-press (>= 260 ms) on built-in "Groups", then drag horizontally onto "Unread"
                mousePress(groupsMouse, groupsMouse.width / 2, groupsMouse.height / 2, Qt.LeftButton)
                tryCompare(strip, "dragFromIndex", 3, 600)
                compare(flick.interactive, false)
                compare(dropBar.visible, true)

                const targetPtInGroups = unreadChip.mapToItem(groupsMouse, unreadChip.width * 0.25, unreadChip.height / 2)
                mouseMove(groupsMouse, targetPtInGroups.x, targetPtInGroups.y)
                compare(strip.dragTargetIndex, 1)

                mouseRelease(groupsMouse, targetPtInGroups.x, targetPtInGroups.y, Qt.LeftButton)
                compare(strip.dragFromIndex, -1)
                compare(flick.interactive, true)
                compare(folderMock.lastReorderedIds, ["all", "groups", "unread", "people", "custom-1"])
                // Dragging MUST NOT spuriously fire selectFolder!
                compare(folderMock.lastSelectedFolderId, "")

                // Normal quick click still selects built-in folder cleanly
                mouseClick(peopleMouse, peopleMouse.width / 2, peopleMouse.height / 2, Qt.LeftButton)
                compare(folderMock.lastSelectedFolderId, "people")
            } finally {
                strip.destroy()
                folderMock.destroy()
            }
        }

        function test_unified_activity_routing_cta_gating_and_group_discussion() {
            // 1. ActivityDetailPane hides Reply (`activityDetailCommentDeepLinkBtn`) when Spaces is OFF
            //    and shows ONE clean primary "Open in browser" button (no duplicate browser buttons!).
            const actMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool experimentalSpacesEnabled: false
                    property string selectedNotificationId: "notif-comment-1"
                    property var notifications: QtObject {
                        property int unreadCount: 1
                        property int needsYouCount: 1
                    }
                    property bool activityQueueActive: false
                    property int activityQueueIndex: -1
                    property int activityQueueTotal: 0
                    property var selectedNotification: ({
                        notificationId: "notif-comment-1",
                        title: "Pilot location proposals",
                        body: "Can we confirm winter storm inspections?",
                        actorName: "Maya Lin",
                        actorAvatarMonogram: "ML",
                        actorAvatarColorIndex: 1,
                        isRead: false,
                        targetType: "none",
                        targetRoomId: "room-comments-1",
                        targetMessageId: "evt-1",
                        targetSpaceId: "space-coastal",
                        targetSpaceName: "Coastal Resilience",
                        targetPostId: "post-1",
                        effectiveUrl: "https://alkem.io/coastal/posts/post-1"
                    })
                    property string openedExternalUrl: ""
                    property int openCommentCalls: 0
                    function openExternalUrl(u) { openedExternalUrl = u }
                    function markNotificationRead(id) {}
                    function openCommentDeepLink(r, m, s, p, t) { openCommentCalls += 1 }
                    function openSpaceFromNotification(s, p, n) {}
                }
            `, testRoot)
            const detailComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/ActivityDetailPane.qml")
            compare(detailComp.status, Component.Ready)
            const detail = detailComp.createObject(testRoot, { appController: actMock, width: 760, height: 600 })
            verify(detail !== null)
            try {
                waitForRendering(detail)
                const replyBtn = findChild(detail, "activityDetailCommentDeepLinkBtn")
                const openBtn = findChild(detail, "activityDetailOpenSpaceBtn")
                verify(replyBtn !== null && openBtn !== null)

                // Spaces OFF: Reply hidden, ONE primary "Open in browser" button!
                compare(replyBtn.visible, false)
                compare(openBtn.visible, true)
                compare(openBtn.variant, "primary")
                compare(openBtn.text, ClarityStrings.spacesOpenInBrowser)
                compare(openBtn.iconSource, ClarityIcons.messageExternalLink)

                // Spaces ON: Reply visible as primary, "Open in Coastal Resilience" demoted to secondary!
                actMock.experimentalSpacesEnabled = true
                compare(replyBtn.visible, true)
                compare(replyBtn.variant, "primary")
                compare(openBtn.visible, true)
                compare(openBtn.variant, "secondary")
                compare(openBtn.iconSource, ClarityIcons.navSpaces)
                replyBtn.clicked()
                compare(actMock.openCommentCalls, 1)
            } finally {
                detail.destroy()
                actMock.destroy()
            }

            // 2. NotificationsFeedPane `+N more in Discussion ›` selects primaryItemId (never jumps to browser)
            //    when Spaces is OFF, and opens in-app Discussion when Spaces is ON!
            const children6 = []
            for (let i = 1; i <= 6; ++i) {
                children6.push({
                    notificationId: "n-grp-" + i,
                    actorName: "User " + i,
                    body: "Reply " + i,
                    timestampText: "1m"
                })
            }
            const feedCtrl = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool experimentalSpacesEnabled: false
                    property string selectedNotificationId: ""
                    property string lastSelectedId: ""
                    property string openedExternalUrl: ""
                    property int openCommentCalls: 0
                    property var notifications: QtObject {
                        property string filter: "all"
                        property string searchQuery: ""
                        property bool earlierMode: false
                        property int unreadCount: 6
                        property int count: 6
                        property int distinctSpaceCount: 1
                        property bool loading: false
                        property bool loadFailed: false
                        property var briefingEntries: []
                    }
                    function selectNotification(id) {
                        lastSelectedId = id
                        selectedNotificationId = id
                    }
                    function openExternalUrl(u) { openedExternalUrl = u }
                    function openCommentDeepLink(r, m, s, p, t) { openCommentCalls += 1 }
                    function openSpaceFromNotification(s, p, n) {}
                }
            `, testRoot)
            feedCtrl.notifications.briefingEntries = [{
                entryType: "group",
                groupId: "grp-1",
                section: "needs_you",
                isExpanded: true,
                primaryItemId: "n-grp-1",
                itemIds: ["n-grp-1", "n-grp-2", "n-grp-3", "n-grp-4", "n-grp-5", "n-grp-6"],
                targetSpaceId: "space-coastal",
                targetSpaceName: "Coastal Resilience",
                targetPostId: "post-1",
                targetTitle: "Pilot location proposals",
                totalCount: 6,
                unreadCount: 6,
                primaryItem: {
                    notificationId: "n-grp-1",
                    targetRoomId: "room-comments-1",
                    targetMessageId: "evt-1",
                    targetSpaceId: "space-coastal",
                    targetPostId: "post-1",
                    effectiveUrl: "https://alkem.io/coastal/posts/post-1"
                },
                children: children6
            }]
            const feedComp = Qt.createComponent("qrc:/qt/qml/Alkemio/App/qml/Notifications/NotificationsFeedPane.qml")
            compare(feedComp.status, Component.Ready)
            const feed = feedComp.createObject(testRoot, { appController: feedCtrl, width: 340, height: 600 })
            verify(feed !== null)
            try {
                waitForRendering(feed)
                const moreRow = findChild(feed, "activityGroupMoreInDiscussion_grp-1")
                verify(moreRow !== null && moreRow.visible)

                // Spaces OFF -> selects primaryItemId in Detail, zero browser jump!
                feed.openGroupInDiscussion(feedCtrl.notifications.briefingEntries[0])
                compare(feedCtrl.lastSelectedId, "n-grp-1")
                compare(feedCtrl.openedExternalUrl, "")
                compare(feedCtrl.openCommentCalls, 0)

                // Spaces ON -> opens in-app Discussion!
                feedCtrl.experimentalSpacesEnabled = true
                feed.openGroupInDiscussion(feedCtrl.notifications.briefingEntries[0])
                compare(feedCtrl.openCommentCalls, 1)
                compare(feedCtrl.openedExternalUrl, "")
            } finally {
                feed.destroy()
                feedCtrl.destroy()
            }

            // 3. NotificationsFeedPane delegates to AlkemioController.openActivityGroupDiscussion(primaryItemId)
            //    when present (unified Rust resolveActivityOpenTarget path).
            const ctrlMock = Qt.createQmlObject(`
                import QtQuick 6.8
                QtObject {
                    property bool experimentalSpacesEnabled: false
                    property string selectedNotificationId: ""
                    property string lastGroupDiscussionId: ""
                    property var notifications: QtObject {
                        property string filter: "all"
                        property string searchQuery: ""
                        property bool earlierMode: false
                        property int unreadCount: 1
                        property int count: 1
                        property int distinctSpaceCount: 1
                        property bool loading: false
                        property bool loadFailed: false
                        property var briefingEntries: []
                    }
                    function selectNotification(id) { selectedNotificationId = id }
                    function openActivityGroupDiscussion(primaryItemId) { lastGroupDiscussionId = primaryItemId }
                }
            `, testRoot)
            const feed2 = feedComp.createObject(testRoot, { appController: ctrlMock, width: 340, height: 600 })
            verify(feed2 !== null)
            try {
                feed2.openGroupInDiscussion({ primaryItemId: "n-grp-primary", targetSpaceId: "space-coastal" })
                compare(ctrlMock.lastGroupDiscussionId, "n-grp-primary")
            } finally {
                feed2.destroy()
                ctrlMock.destroy()
            }
        }
    }
}
