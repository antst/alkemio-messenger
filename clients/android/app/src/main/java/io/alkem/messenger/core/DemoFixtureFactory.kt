package io.alkem.messenger.core

import io.alkem.messenger.platform.CallAudioRoute
import io.alkem.messenger.platform.CallParticipantSnapshot
import io.alkem.messenger.ui.collab.AkdlDecoder
import io.alkem.messenger.ui.collab.AkdlEncoder
import io.alkem.messenger.ui.collab.AkdlOp
import io.alkem.messenger.ui.collab.AkdlRect
import uniffi.alkemio_ffi.BoardCursor
import uniffi.alkemio_ffi.BoardCursorKind
import uniffi.alkemio_ffi.BoardDrawItem
import uniffi.alkemio_ffi.BoardFillStyle
import uniffi.alkemio_ffi.BoardFrameInfo
import uniffi.alkemio_ffi.BoardHandle
import uniffi.alkemio_ffi.BoardHandleKind
import uniffi.alkemio_ffi.BoardLaserTrail
import uniffi.alkemio_ffi.BoardLayer
import uniffi.alkemio_ffi.BoardOverlay
import uniffi.alkemio_ffi.BoardPoint
import uniffi.alkemio_ffi.BoardPointerButton
import uniffi.alkemio_ffi.BoardPointerTool
import uniffi.alkemio_ffi.BoardRect
import uniffi.alkemio_ffi.BoardSelectionBox
import uniffi.alkemio_ffi.BoardSnapGuide
import uniffi.alkemio_ffi.BoardStrokeStyle
import uniffi.alkemio_ffi.BoardStyleField
import uniffi.alkemio_ffi.BoardStylePatch
import uniffi.alkemio_ffi.BoardStyleSummary
import uniffi.alkemio_ffi.BoardTextAlign
import uniffi.alkemio_ffi.BoardTimer
import uniffi.alkemio_ffi.BoardTool
import uniffi.alkemio_ffi.BoardUiState
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.CollabStatus
import uniffi.alkemio_ffi.Collaborator
import uniffi.alkemio_ffi.DocumentIntent
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiActivityBriefingSection
import uniffi.alkemio_ffi.FfiActorCapabilities
import uniffi.alkemio_ffi.FfiActorKind
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiAlkemioSearchBucket
import uniffi.alkemio_ffi.FfiAlkemioSearchHit
import uniffi.alkemio_ffi.FfiAppBadgeMode
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiAppearancePreference
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiCachedPdfDocument
import uniffi.alkemio_ffi.FfiCallConnectionState
import uniffi.alkemio_ffi.FfiCallLayoutMode
import uniffi.alkemio_ffi.FfiChatFolder
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiContinueWorkingItem
import uniffi.alkemio_ffi.FfiEventContentView
import uniffi.alkemio_ffi.FfiForumCategoryView
import uniffi.alkemio_ffi.FfiForumView
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiInvitationAction
import uniffi.alkemio_ffi.FfiJoiningSpacePreview
import uniffi.alkemio_ffi.FfiLinkContentView
import uniffi.alkemio_ffi.FfiMediaKind
import uniffi.alkemio_ffi.FfiMemberRole
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiNotificationScope
import uniffi.alkemio_ffi.FfiNotificationSound
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollOptionItem
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostCan
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostDraftKind
import uniffi.alkemio_ffi.FfiPostDraftPublishState
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiPostRoomRef
import uniffi.alkemio_ffi.FfiPostStatus
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiProfileVisibility
import uniffi.alkemio_ffi.FfiReactionGroup
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiSpaceActorSummary
import uniffi.alkemio_ffi.FfiSpaceApplicationForm
import uniffi.alkemio_ffi.FfiSpaceApplicationQuestion
import uniffi.alkemio_ffi.FfiSpaceAudience
import uniffi.alkemio_ffi.FfiSpaceCan
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceDocumentSummary
import uniffi.alkemio_ffi.FfiSpaceKind
import uniffi.alkemio_ffi.FfiSpaceMemberItem
import uniffi.alkemio_ffi.FfiSpaceMembershipStatus
import uniffi.alkemio_ffi.FfiSpaceMembershipSummary
import uniffi.alkemio_ffi.FfiSpacePostDraft
import uniffi.alkemio_ffi.FfiSpaceStage
import uniffi.alkemio_ffi.FfiSpaceStatus
import uniffi.alkemio_ffi.FfiSpaceSummary
import uniffi.alkemio_ffi.FfiWorkObjectKind
import uniffi.alkemio_ffi.FfiWopiDocumentSession
import uniffi.alkemio_ffi.FfiRoomMember
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSendKeyBehavior
import uniffi.alkemio_ffi.FfiSendState
import uniffi.alkemio_ffi.FfiSharedContentCounts
import uniffi.alkemio_ffi.FfiSharedContentItem
import uniffi.alkemio_ffi.FfiSharedContentKind
import uniffi.alkemio_ffi.FfiSyncStatus
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiUrlPreview
import uniffi.alkemio_ffi.FfiUserContactPolicy
import uniffi.alkemio_ffi.FfiUserDirectoryEntry
import uniffi.alkemio_ffi.MemoAttributes
import uniffi.alkemio_ffi.MemoCell
import uniffi.alkemio_ffi.MemoFlow
import uniffi.alkemio_ffi.MemoListLevel
import uniffi.alkemio_ffi.MemoMark
import uniffi.alkemio_ffi.MemoMarkKind
import uniffi.alkemio_ffi.MemoNodeKind
import uniffi.alkemio_ffi.MemoParagraph
import uniffi.alkemio_ffi.MemoPoint
import uniffi.alkemio_ffi.MemoRun
import uniffi.alkemio_ffi.MemoSegment
import uniffi.alkemio_ffi.MemoSelection
import uniffi.alkemio_ffi.MemoSnapshot

/**
 * Synthetic, zero-PII Demo/Fixture data factory used for interactive Demo Mode and
 * automated Visual QA screenshots across phone and tablet breakpoints.
 */
object DemoFixtureFactory {
    const val MY_ACTOR_ID = "demo-actor-me"
    const val DEMO_IMAGE_MXC = "mxc://example.org/demo-clarity-preview"
    const val DEMO_VOICE_MXC = "mxc://example.org/demo-voice-note"
    const val DEMO_FILE_MXC = "mxc://example.org/demo-clarity-spec-pdf"
    private const val BASE_TS_MS = 1_766_200_000_000L

    // Canonical lowercase dashed UUIDs for Activity notifications & linked posts/requests
    // so Rust `group_activity_briefing_items` parses every Demo Mode ID cleanly on device.
    const val DEMO_NOTIF_1_ID = "10000000-0000-4000-8000-000000000001"
    const val DEMO_NOTIF_2_ID = "10000000-0000-4000-8000-000000000002"
    const val DEMO_NOTIF_3_ID = "10000000-0000-4000-8000-000000000003"
    const val DEMO_NOTIF_4_ID = "10000000-0000-4000-8000-000000000004"
    const val DEMO_NOTIF_POLL_1_ID = "10000000-0000-4000-8000-000000000005"
    const val DEMO_NOTIF_GRP_M1_ID = "10000000-0000-4000-8000-000000000011"
    const val DEMO_NOTIF_GRP_M2_ID = "10000000-0000-4000-8000-000000000012"
    const val DEMO_NOTIF_GRP_M3_ID = "10000000-0000-4000-8000-000000000013"
    const val DEMO_NOTIF_GRP_MV1_ID = "10000000-0000-4000-8000-000000000021"
    const val DEMO_NOTIF_GRP_MV2_ID = "10000000-0000-4000-8000-000000000022"
    const val DEMO_NOTIF_STILL_OPEN_ID = "10000000-0000-4000-8000-000000000031"
    const val DEMO_NOTIF_DOC_PDF_1_ID = "10000000-0000-4000-8000-000000000041"
    const val DEMO_NOTIF_DOC_OFFICE_1_ID = "10000000-0000-4000-8000-000000000042"
    const val DEMO_POST_POLL_1_ID = "20000000-0000-4000-8000-000000000001"
    const val DEMO_POST_CALLOUT_1_ID = "20000000-0000-4000-8000-000000000002"
    const val DEMO_POST_DOC_OFFICE_1_ID = "20000000-0000-4000-8000-000000000003"
    const val DEMO_REQ_OPEN_ENERGY_1_ID = "30000000-0000-4000-8000-000000000001"
    const val DEMO_REQ_STILL_OPEN_ID = "30000000-0000-4000-8000-000000000002"

    fun defaultPreferences(): FfiAppPreferences = FfiAppPreferences(
        sendKey = FfiSendKeyBehavior.ENTER,
        showLinkPreviews = true,
        showArchivedChats = false,
        appearance = FfiAppearancePreference.SYSTEM,
        closeToTray = false,
        launchAtLogin = false,
        sendReadReceipts = true,
        sendTypingIndicators = true,
        notificationsEnabled = true,
        notificationScope = FfiNotificationScope.ALL_MESSAGES,
        showMessagePreview = true,
        playSound = true,
        sound = FfiNotificationSound.DEFAULT,
        playSoundInOpenChat = false,
        muteSoundsInCall = true,
        badgeMode = FfiAppBadgeMode.UNREAD_MESSAGES,
        experimentalSpacesEnabled = false,
    )

    fun defaultAccountPrivacy(): FfiAccountPrivacySettings = FfiAccountPrivacySettings(
        chatContact = FfiUserContactPolicy.ANY_REGISTERED,
        allowEmailContact = false,
        profileVisibility = FfiProfileVisibility.REGISTERED,
        showContributionRolesPublicly = true,
    )

    fun myProfile(): FfiActorProfile = FfiActorProfile(
        id = MY_ACTOR_ID,
        isSelf = true,
        actorType = "User",
        kind = FfiActorKind.User,
        handle = "elena",
        displayName = "Elena Vance",
        tagline = "Design Systems Lead",
        description = "Building calm, fast messaging across mobile and desktop.",
        avatarFileId = null,
        avatarMxcUri = null,
        avatarMonogram = "EV",
        avatarColorIndex = 0u,
        locationCity = null,
        locationCountry = null,
        locationDisplay = null,
        firstName = "Elena",
        lastName = "Vance",
        email = null,
        phone = null,
        skills = emptyList(),
        keywords = emptyList(),
        agentKind = null,
        knowledgeDescription = null,
        legalName = null,
        domain = null,
        website = null,
        contactEmail = null,
        links = emptyList(),
        can = FfiActorCapabilities(
            read = true,
            update = true,
            delete = false,
            message = true,
            invite = true,
        ),
    )

    fun rooms(): List<FfiRoomSummary> = listOf(
        FfiRoomSummary(
            id = "room-design",
            matrixRoomId = "!design:example.org",
            kind = FfiRoomKind.GROUP,
            title = "Product Design",
            topic = "Alkemio Clarity Android & adaptive shell",
            avatarMxc = null,
            avatarMonogram = "PD",
            avatarColorIndex = 0u,
            unreadCount = 0u,
            highlightCount = 0u,
            lastMessageId = "demo-m6",
            lastMessagePreview = "Pushed the updated Compose typography pass — ready for review.",
            lastMessageTsMs = BASE_TS_MS - 15_000L,
            typingActorIds = emptyList(),
            typingNames = emptyList(),
            isPinned = true,
            isMuted = false,
            isArchived = false,
            isMarkedUnread = false,
            draftText = null,
            peerPresence = null,
            fullyReadEventId = "demo-m4",
            fullyReadUpToTsMs = BASE_TS_MS - 180_000L,
            peerReadEventId = "demo-m4",
            peerReadUpToTsMs = BASE_TS_MS - 120_000L,
            directPeerId = null,
            isVirtualContributor = false,
            canEditInfo = true,
            canInvite = true,
            canKickBan = true,
            canManageRoles = true,
            canResetConversation = false,
            activeCallId = null,
            activeCallParticipants = emptyList(),
            activeCallMemberships = emptyList(),
            folderIds = listOf("folder-work"),
        ),
        FfiRoomSummary(
            id = "room-sofia",
            matrixRoomId = "!sofia:example.org",
            kind = FfiRoomKind.DIRECT,
            title = "Sofia Lind",
            topic = null,
            avatarMxc = null,
            avatarMonogram = "SL",
            avatarColorIndex = 4u,
            unreadCount = 2u,
            highlightCount = 0u,
            lastMessageId = "demo-s1",
            lastMessagePreview = "Sent over the Lucide vector icons",
            lastMessageTsMs = BASE_TS_MS - 180_000L,
            typingActorIds = listOf("demo-sofia"),
            typingNames = listOf("Sofia"),
            isPinned = false,
            isMuted = false,
            isArchived = false,
            isMarkedUnread = false,
            draftText = null,
            peerPresence = FfiPresenceState.ONLINE,
            fullyReadEventId = null,
            fullyReadUpToTsMs = null,
            peerReadEventId = null,
            peerReadUpToTsMs = BASE_TS_MS - 200_000L,
            directPeerId = "demo-sofia",
            isVirtualContributor = false,
            canEditInfo = false,
            canInvite = false,
            canKickBan = false,
            canManageRoles = false,
            canResetConversation = false,
            activeCallId = null,
            activeCallParticipants = emptyList(),
            activeCallMemberships = emptyList(),
            folderIds = listOf("folder-work"),
        ),
        FfiRoomSummary(
            id = "room-release",
            matrixRoomId = "!release:example.org",
            kind = FfiRoomKind.GROUP,
            title = "Release Sync",
            topic = "Weekly shipping cadence",
            avatarMxc = null,
            avatarMonogram = "RS",
            avatarColorIndex = 2u,
            unreadCount = 4u,
            highlightCount = 1u,
            lastMessageId = "demo-r1",
            lastMessagePreview = "Started a video call",
            lastMessageTsMs = BASE_TS_MS - 420_000L,
            typingActorIds = emptyList(),
            typingNames = emptyList(),
            isPinned = false,
            isMuted = false,
            isArchived = false,
            isMarkedUnread = false,
            draftText = null,
            peerPresence = null,
            fullyReadEventId = null,
            fullyReadUpToTsMs = null,
            peerReadEventId = null,
            peerReadUpToTsMs = null,
            directPeerId = null,
            isVirtualContributor = false,
            canEditInfo = true,
            canInvite = true,
            canKickBan = false,
            canManageRoles = false,
            canResetConversation = false,
            activeCallId = "call-sync",
            activeCallParticipants = listOf("demo-marcus", "demo-priya"),
            activeCallMemberships = emptyList(),
            folderIds = listOf("folder-work"),
        ),
        FfiRoomSummary(
            id = "room-marcus",
            matrixRoomId = "!marcus:example.org",
            kind = FfiRoomKind.DIRECT,
            title = "Marcus Chen",
            topic = null,
            avatarMxc = null,
            avatarMonogram = "MC",
            avatarColorIndex = 1u,
            unreadCount = 0u,
            highlightCount = 0u,
            lastMessageId = "demo-mc1",
            lastMessagePreview = "Sounds good, talk tomorrow",
            lastMessageTsMs = BASE_TS_MS - 1_800_000L,
            typingActorIds = emptyList(),
            typingNames = emptyList(),
            isPinned = false,
            isMuted = false,
            isArchived = false,
            isMarkedUnread = false,
            draftText = "Let's finalize the Android rollout checklist",
            peerPresence = FfiPresenceState.UNAVAILABLE,
            fullyReadEventId = null,
            fullyReadUpToTsMs = null,
            peerReadEventId = null,
            peerReadUpToTsMs = BASE_TS_MS - 1_700_000L,
            directPeerId = "demo-marcus",
            isVirtualContributor = false,
            canEditInfo = false,
            canInvite = false,
            canKickBan = false,
            canManageRoles = false,
            canResetConversation = false,
            activeCallId = null,
            activeCallParticipants = emptyList(),
            activeCallMemberships = emptyList(),
            folderIds = emptyList(),
        ),
        FfiRoomSummary(
            id = "room-ci",
            matrixRoomId = "!ci:example.org",
            kind = FfiRoomKind.GROUP,
            title = "CI & Alerts",
            topic = null,
            avatarMxc = null,
            avatarMonogram = "CI",
            avatarColorIndex = 3u,
            unreadCount = 12u,
            highlightCount = 0u,
            lastMessageId = "demo-ci1",
            lastMessagePreview = "Build #412 passed on Android, macOS & Linux",
            lastMessageTsMs = BASE_TS_MS - 3_600_000L,
            typingActorIds = emptyList(),
            typingNames = emptyList(),
            isPinned = false,
            isMuted = true,
            isArchived = false,
            isMarkedUnread = false,
            draftText = null,
            peerPresence = null,
            fullyReadEventId = null,
            fullyReadUpToTsMs = null,
            peerReadEventId = null,
            peerReadUpToTsMs = null,
            directPeerId = null,
            isVirtualContributor = false,
            canEditInfo = false,
            canInvite = false,
            canKickBan = false,
            canManageRoles = false,
            canResetConversation = false,
            activeCallId = null,
            activeCallParticipants = emptyList(),
            activeCallMemberships = emptyList(),
            folderIds = emptyList(),
        ),
        FfiRoomSummary(
            id = "room-ai",
            matrixRoomId = "!ai:example.org",
            kind = FfiRoomKind.DIRECT,
            title = "Alkemio Guidance",
            topic = null,
            avatarMxc = null,
            avatarMonogram = "AG",
            avatarColorIndex = 6u,
            unreadCount = 0u,
            highlightCount = 0u,
            lastMessageId = "demo-ai1",
            lastMessagePreview = "Here's a summary of the Clarity 4 · 8 · 16 spacing tokens.",
            lastMessageTsMs = BASE_TS_MS - 7_200_000L,
            typingActorIds = emptyList(),
            typingNames = emptyList(),
            isPinned = false,
            isMuted = false,
            isArchived = false,
            isMarkedUnread = false,
            draftText = null,
            peerPresence = null,
            fullyReadEventId = null,
            fullyReadUpToTsMs = null,
            peerReadEventId = null,
            peerReadUpToTsMs = null,
            directPeerId = "demo-ai",
            isVirtualContributor = true,
            canEditInfo = false,
            canInvite = false,
            canKickBan = false,
            canManageRoles = false,
            canResetConversation = true,
            activeCallId = null,
            activeCallParticipants = emptyList(),
            activeCallMemberships = emptyList(),
            folderIds = emptyList(),
        ),
    )

    fun folders(): List<FfiChatFolderSummary> = listOf(
        FfiChatFolderSummary(
            folder = FfiChatFolder("all", FfiChatFolderKind.ALL, "All", null, 0u, false, false),
            chatCount = 6u,
            unreadChatCount = 2u,
            mutedUnreadChatCount = 1u,
            mentionCount = 1u,
        ),
        FfiChatFolderSummary(
            folder = FfiChatFolder("unread", FfiChatFolderKind.UNREAD, "Unread", null, 1u, false, true),
            chatCount = 2u,
            unreadChatCount = 2u,
            mutedUnreadChatCount = 0u,
            mentionCount = 1u,
        ),
        FfiChatFolderSummary(
            folder = FfiChatFolder("people", FfiChatFolderKind.PEOPLE, "People", null, 2u, false, true),
            chatCount = 3u,
            unreadChatCount = 1u,
            mutedUnreadChatCount = 0u,
            mentionCount = 0u,
        ),
        FfiChatFolderSummary(
            folder = FfiChatFolder("groups", FfiChatFolderKind.GROUPS, "Groups", null, 3u, false, true),
            chatCount = 3u,
            unreadChatCount = 1u,
            mutedUnreadChatCount = 1u,
            mentionCount = 1u,
        ),
        FfiChatFolderSummary(
            folder = FfiChatFolder("folder-work", FfiChatFolderKind.CUSTOM, "Core Team", "⚡", 4u, false, true),
            chatCount = 3u,
            unreadChatCount = 2u,
            mutedUnreadChatCount = 0u,
            mentionCount = 1u,
        ),
    )

    fun roomMembers(): List<FfiRoomMember> = listOf(
        FfiRoomMember(MY_ACTOR_ID, "@elena:example.org", "Elena Vance", null, "EV", 0u, FfiMemberRole.ADMIN, FfiPresenceState.ONLINE),
        FfiRoomMember("demo-marcus", "@marcus:example.org", "Marcus Chen", null, "MC", 1u, FfiMemberRole.MODERATOR, FfiPresenceState.ONLINE),
        FfiRoomMember("demo-priya", "@priya:example.org", "Priya Patel", null, "PP", 2u, FfiMemberRole.MEMBER, FfiPresenceState.UNAVAILABLE),
        FfiRoomMember("demo-sofia", "@sofia:example.org", "Sofia Lind", null, "SL", 4u, FfiMemberRole.MEMBER, FfiPresenceState.ONLINE),
    )

    fun directoryUsers(): List<FfiUserDirectoryEntry> = listOf(
        FfiUserDirectoryEntry("demo-sofia", "@sofia:example.org", "Sofia Lind", null, "SL", 4u),
        FfiUserDirectoryEntry("demo-marcus", "@marcus:example.org", "Marcus Chen", null, "MC", 1u),
        FfiUserDirectoryEntry("demo-priya", "@priya:example.org", "Priya Patel", null, "PP", 2u),
        FfiUserDirectoryEntry("demo-noah", "@noah:example.org", "Noah Becker", null, "NB", 5u),
    )

    fun timeline(roomId: String): List<FfiTimelineItem> {
        val reactions = listOf(
            FfiReactionGroup("👍", 4u, true, "r1", listOf("Elena Vance", "Marcus Chen")),
            FfiReactionGroup("🚀", 2u, false, null, listOf("Sofia Lind")),
        )
        return listOf(
            FfiTimelineItem(
                id = "demo-m1",
                matrixEventId = "\$demo-m1",
                roomId = roomId,
                senderId = "demo-marcus",
                senderName = "Marcus Chen",
                senderAvatarMxc = null,
                senderAvatarMonogram = "MC",
                senderAvatarColorIndex = 1u,
                timestampMs = BASE_TS_MS - 600_000L,
                bodyPlain = "Kicking off the Android Jetpack Compose Clarity shell today. Spec: https://example.org/clarity\n\nSecond paragraph confirming the 4 dp paragraph rhythm inside a single message.",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Kicking off the Android Jetpack Compose Clarity shell today. Spec: "),
                            FfiInlineSpan.Link("example.org/clarity", "https://example.org/clarity"),
                        ),
                    ),
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Second paragraph confirming the "),
                            FfiInlineSpan.Bold("4 dp"),
                            FfiInlineSpan.Text(" paragraph rhythm inside a single message."),
                        ),
                    ),
                    FfiRichBlock.Quote(
                        listOf(FfiInlineSpan.Text("Calm visual hierarchy, zero matrix jargon, instant SQLite paint.")),
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Kicking off the Android Jetpack Compose Clarity shell today. Spec: "),
                            FfiInlineSpan.Link("example.org/clarity", "https://example.org/clarity"),
                        ),
                    ),
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Second paragraph confirming the "),
                            FfiInlineSpan.Bold("4 dp"),
                            FfiInlineSpan.Text(" paragraph rhythm inside a single message."),
                        ),
                    ),
                    FfiRichBlock.Quote(
                        listOf(FfiInlineSpan.Text("Calm visual hierarchy, zero matrix jargon, instant SQLite paint.")),
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = true,
            ),
            FfiTimelineItem(
                id = "demo-m2",
                matrixEventId = "\$demo-m2",
                roomId = roomId,
                senderId = "demo-sofia",
                senderName = "Sofia Lind",
                senderAvatarMxc = null,
                senderAvatarMonogram = "SL",
                senderAvatarColorIndex = 4u,
                timestampMs = BASE_TS_MS - 360_000L,
                bodyPlain = "Verified the 4 · 8 · 16 spacing tokens and whisper-subtle surfaceOwn tint.",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Verified the 4 · 8 · 16 spacing tokens and whisper-subtle surfaceOwn tint.")),
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Verified the 4 · 8 · 16 spacing tokens and whisper-subtle surfaceOwn tint.")),
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = DEMO_VOICE_MXC,
                mediaMimeType = "audio/mp4",
                mediaFilename = "voice-note.m4a",
                mediaKind = FfiMediaKind.VOICE_NOTE,
                mediaDurationMs = 24_000UL,
                isVoiceNote = true,
                isRedacted = false,
                isEdited = false,
                replyToId = "demo-m1",
                replySenderName = "Marcus Chen",
                replyPreviewSnippet = "Kicking off the Android Jetpack Compose Clarity shell today.",
                replyQuoteExcerpt = null,
                threadRootId = null,
                threadReplyCount = 2u,
                reactions = reactions,
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = false,
            ),
            FfiTimelineItem(
                id = "demo-m3",
                matrixEventId = "\$demo-m3",
                roomId = roomId,
                senderId = MY_ACTOR_ID,
                senderName = "Elena Vance",
                senderAvatarMxc = null,
                senderAvatarMonogram = "EV",
                senderAvatarColorIndex = 0u,
                timestampMs = BASE_TS_MS - 240_000L,
                bodyPlain = "Awesome! Our outgoing turn stays in one continuous surfaceOwn panel with zero interior seams.",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Awesome! Our outgoing turn stays in one continuous "),
                            FfiInlineSpan.Code("surfaceOwn"),
                            FfiInlineSpan.Text(" panel with zero interior seams."),
                        ),
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(
                            FfiInlineSpan.Text("Awesome! Our outgoing turn stays in one continuous "),
                            FfiInlineSpan.Code("surfaceOwn"),
                            FfiInlineSpan.Text(" panel with zero interior seams."),
                        ),
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = "demo-m2",
                replySenderName = "Sofia Lind",
                replyPreviewSnippet = "Verified the 4 · 8 · 16 spacing tokens and whisper-subtle surfaceOwn tint.",
                replyQuoteExcerpt = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = false,
            ),
            FfiTimelineItem(
                id = "demo-m4",
                matrixEventId = "\$demo-m4",
                roomId = roomId,
                senderId = MY_ACTOR_ID,
                senderName = "Elena Vance",
                senderAvatarMxc = null,
                senderAvatarMonogram = "EV",
                senderAvatarColorIndex = 0u,
                timestampMs = BASE_TS_MS - 180_000L,
                bodyPlain = "Nested code blocks and file cards flip cleanly to surfaceCanvas:",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Nested code blocks and file cards flip cleanly to surfaceCanvas:")),
                    ),
                    FfiRichBlock.CodeBlock(
                        language = "kotlin",
                        code = "val surfaceOwn = ClarityTheme.colors.surfaceOwn // #F6F9FA / #1F2327",
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Nested code blocks and file cards flip cleanly to surfaceCanvas:")),
                    ),
                    FfiRichBlock.CodeBlock(
                        language = "kotlin",
                        code = "val surfaceOwn = ClarityTheme.colors.surfaceOwn // #F6F9FA / #1F2327",
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = DEMO_FILE_MXC,
                mediaMimeType = "application/pdf",
                mediaFilename = "Clarity-Android-Spec-v1.pdf",
                mediaKind = FfiMediaKind.FILE,
                mediaSizeBytes = 1_248_000UL,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = true,
                startsNewDayUtc = false,
            ),
            FfiTimelineItem(
                id = "demo-m5",
                matrixEventId = "\$demo-m5",
                roomId = roomId,
                senderId = "demo-priya",
                senderName = "Priya Patel",
                senderAvatarMxc = null,
                senderAvatarMonogram = "PP",
                senderAvatarColorIndex = 2u,
                timestampMs = BASE_TS_MS - 60_000L,
                bodyPlain = "Looks crisp in both Light and Dark themes!",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Looks crisp in both Light and Dark themes!")),
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Looks crisp in both Light and Dark themes!")),
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = DEMO_IMAGE_MXC,
                mediaMimeType = "image/png",
                mediaFilename = "clarity-palette-preview.png",
                mediaKind = FfiMediaKind.IMAGE,
                mediaWidth = 800u,
                mediaHeight = 450u,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = false,
            ),
            FfiTimelineItem(
                id = "demo-m6",
                matrixEventId = "\$demo-m6",
                roomId = roomId,
                senderId = MY_ACTOR_ID,
                senderName = "Elena Vance",
                senderAvatarMxc = null,
                senderAvatarMonogram = "EV",
                senderAvatarColorIndex = 0u,
                timestampMs = BASE_TS_MS - 15_000L,
                bodyPlain = "Pushed the updated Compose typography pass — ready for review.",
                bodyHtml = null,
                richBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Pushed the updated Compose typography pass — ready for review.")),
                    ),
                ),
                displayRichBlocks = listOf(
                    FfiRichBlock.Paragraph(
                        listOf(FfiInlineSpan.Text("Pushed the updated Compose typography pass — ready for review.")),
                    ),
                ),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = false,
            ),
        )
    }

    fun threadReplies(roomId: String, rootId: String): List<FfiTimelineItem> = listOf(
        FfiTimelineItem(
            id = "demo-t1",
            matrixEventId = "\$demo-t1",
            roomId = roomId,
            senderId = "demo-marcus",
            senderName = "Marcus Chen",
            senderAvatarMxc = null,
            senderAvatarMonogram = "MC",
            senderAvatarColorIndex = 1u,
            timestampMs = BASE_TS_MS - 300_000L,
            bodyPlain = "Double-checked High Contrast borders — 1 dp separator perimeter looks super sharp.",
            bodyHtml = null,
            richBlocks = listOf(
                FfiRichBlock.Paragraph(
                    listOf(FfiInlineSpan.Text("Double-checked High Contrast borders — 1 dp separator perimeter looks super sharp.")),
                ),
            ),
            displayRichBlocks = listOf(
                FfiRichBlock.Paragraph(
                    listOf(FfiInlineSpan.Text("Double-checked High Contrast borders — 1 dp separator perimeter looks super sharp.")),
                ),
            ),
            mentionedUserIds = emptyList(),
            mentionsRoom = false,
            mediaMxcUri = null,
            mediaMimeType = null,
            mediaFilename = null,
            isVoiceNote = false,
            isRedacted = false,
            isEdited = false,
            replyToId = null,
            threadRootId = rootId,
            threadReplyCount = 0u,
            reactions = emptyList(),
            sendState = FfiSendState.SENT,
            localEchoId = null,
            serverTsObserved = true,
            isGroupedWithPrevious = false,
            startsNewDayUtc = false,
        ),
        FfiTimelineItem(
            id = "demo-t2",
            matrixEventId = "\$demo-t2",
            roomId = roomId,
            senderId = MY_ACTOR_ID,
            senderName = "Elena Vance",
            senderAvatarMxc = null,
            senderAvatarMonogram = "EV",
            senderAvatarColorIndex = 0u,
            timestampMs = BASE_TS_MS - 270_000L,
            bodyPlain = "Agreed — locking this in across Android, iOS, macOS, and Linux.",
            bodyHtml = null,
            richBlocks = listOf(
                FfiRichBlock.Paragraph(
                    listOf(FfiInlineSpan.Text("Agreed — locking this in across Android, iOS, macOS, and Linux.")),
                ),
            ),
            displayRichBlocks = listOf(
                FfiRichBlock.Paragraph(
                    listOf(FfiInlineSpan.Text("Agreed — locking this in across Android, iOS, macOS, and Linux.")),
                ),
            ),
            mentionedUserIds = emptyList(),
            mentionsRoom = false,
            mediaMxcUri = null,
            mediaMimeType = null,
            mediaFilename = null,
            isVoiceNote = false,
            isRedacted = false,
            isEdited = false,
            replyToId = null,
            threadRootId = rootId,
            threadReplyCount = 0u,
            reactions = emptyList(),
            sendState = FfiSendState.SENT,
            localEchoId = null,
            serverTsObserved = true,
            isGroupedWithPrevious = false,
            startsNewDayUtc = false,
        ),
    )

    fun sharedContentCounts(): FfiSharedContentCounts = FfiSharedContentCounts(
        mediaCount = 1u,
        filesCount = 2u,
        linksCount = 1u,
    )

    fun sharedContent(roomId: String, kind: FfiSharedContentKind): List<FfiSharedContentItem> = when (kind) {
        FfiSharedContentKind.MEDIA -> listOf(
            FfiSharedContentItem(
                messageId = "demo-m5",
                roomId = roomId,
                senderId = "demo-priya",
                senderName = "Priya Patel",
                timestampMs = BASE_TS_MS - 60_000L,
                kind = FfiSharedContentKind.MEDIA,
                mediaKind = FfiMediaKind.IMAGE,
                mxcUri = DEMO_IMAGE_MXC,
                mimeType = "image/png",
                filename = "clarity-palette-preview.png",
                width = 800u,
                height = 450u,
                sizeBytes = 94_000UL,
                durationMs = null,
                isVoiceNote = false,
                url = null,
                urlDomain = null,
                textSnippet = null,
            ),
        )
        FfiSharedContentKind.FILES -> listOf(
            FfiSharedContentItem(
                messageId = "demo-m4",
                roomId = roomId,
                senderId = MY_ACTOR_ID,
                senderName = "Elena Vance",
                timestampMs = BASE_TS_MS - 180_000L,
                kind = FfiSharedContentKind.FILES,
                mediaKind = FfiMediaKind.FILE,
                mxcUri = DEMO_FILE_MXC,
                mimeType = "application/pdf",
                filename = "Clarity-Android-Spec-v1.pdf",
                width = null,
                height = null,
                sizeBytes = 1_248_000UL,
                durationMs = null,
                isVoiceNote = false,
                url = null,
                urlDomain = null,
                textSnippet = null,
            ),
            FfiSharedContentItem(
                messageId = "demo-m2",
                roomId = roomId,
                senderId = "demo-sofia",
                senderName = "Sofia Lind",
                timestampMs = BASE_TS_MS - 360_000L,
                kind = FfiSharedContentKind.FILES,
                mediaKind = FfiMediaKind.VOICE_NOTE,
                mxcUri = DEMO_VOICE_MXC,
                mimeType = "audio/mp4",
                filename = "voice-note.m4a",
                width = null,
                height = null,
                sizeBytes = 192_000UL,
                durationMs = 24_000UL,
                isVoiceNote = true,
                url = null,
                urlDomain = null,
                textSnippet = null,
            ),
        )
        FfiSharedContentKind.LINKS -> listOf(
            FfiSharedContentItem(
                messageId = "demo-m1",
                roomId = roomId,
                senderId = "demo-marcus",
                senderName = "Marcus Chen",
                timestampMs = BASE_TS_MS - 600_000L,
                kind = FfiSharedContentKind.LINKS,
                mediaKind = null,
                mxcUri = null,
                mimeType = null,
                filename = null,
                width = null,
                height = null,
                sizeBytes = null,
                durationMs = null,
                isVoiceNote = false,
                url = "https://example.org/clarity",
                urlDomain = "example.org",
                textSnippet = "Alkemio Clarity Design System Specification",
            ),
        )
    }

    fun urlPreviews(): Map<String, FfiUrlPreview> = mapOf(
        "https://example.org/clarity" to FfiUrlPreview(
            url = "https://example.org/clarity",
            canonicalUrl = "https://example.org/clarity",
            siteName = "Alkemio",
            title = "Alkemio Clarity — Cross-Platform Design System",
            description = "Unified calm tokens, typography, and adaptive mobile/desktop layouts.",
            imageLocalPath = null,
        ),
    )

    fun notifications(): List<FfiAlkemioNotificationItem> = listOf(
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_1_ID,
            category = "Memo",
            kind = "mention",
            title = "Marcus Chen · Climate Lab Policy Sprint",
            body = "Can we include the 2026 accessibility benchmarks before Friday's stakeholder review?",
            actorName = "Marcus Chen",
            actorAvatarMxc = null,
            actorAvatarMonogram = "MC",
            actorAvatarColorIndex = 1u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 300_000L,
            browserUrl = "https://example.org/climate-lab/collaboration/policy-sprint",
            documentTarget = FfiNotificationDocumentTarget(
                id = "doc-memo-policy",
                kind = DocumentKind.MEMO,
                title = "Climate Lab Policy Sprint",
                url = "https://example.org/climate-lab/collaboration/policy-sprint",
            ),
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_2_ID,
            category = "Whiteboard",
            kind = "post_published",
            title = "Sofia Lind · Clarity Mobile System Map",
            body = "Published a new whiteboard mapping adaptive breakpoints and stylus workflows.",
            actorName = "Sofia Lind",
            actorAvatarMxc = null,
            actorAvatarMonogram = "SL",
            actorAvatarColorIndex = 4u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 2_400_000L,
            browserUrl = "https://example.org/design-systems/collaboration/system-map",
            documentTarget = FfiNotificationDocumentTarget(
                id = "doc-board-system",
                kind = DocumentKind.WHITEBOARD,
                title = "Clarity Mobile System Map",
                url = "https://example.org/design-systems/collaboration/system-map",
            ),
            targetSpaceId = "space-cities-hub",
            targetSpaceName = "European Cities Hub",
            briefingSection = FfiActivityBriefingSection.MOVED,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_3_ID,
            category = "post",
            kind = "comment",
            title = "Urban Mobility Working Group",
            body = "Priya Patel commented on Stage 1 baseline notes: \"Winter cycle-lane ridership figures are ready for Thursday's partner synthesis.\"",
            actorName = "Priya Patel",
            actorAvatarMxc = null,
            actorAvatarMonogram = "PP",
            actorAvatarColorIndex = 2u,
            isRead = true,
            createdAtMs = BASE_TS_MS - 10_800_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/stage-1-baseline-notes",
            documentTarget = null,
            targetRoomId = "room-post-comments",
            targetMessageId = "disc-m2",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_CALLOUT_1_ID,
            briefingSection = FfiActivityBriefingSection.EARLIER,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_4_ID,
            category = "SPACE_MEMBER",
            kind = "invitation_received",
            title = "Open Energy Transition",
            body = "Noah Becker invited you to collaborate as a contributor.",
            actorName = "Noah Becker",
            actorAvatarMxc = null,
            actorAvatarMonogram = "NB",
            actorAvatarColorIndex = 5u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 18_000_000L,
            browserUrl = "https://example.org/spaces/open-energy",
            documentTarget = null,
            targetSpaceId = "space-open-energy",
            targetSpaceName = "Open Energy Transition",
            targetRequestId = DEMO_REQ_OPEN_ENERGY_1_ID,
            invitationAction = FfiInvitationAction(
                requestId = DEMO_REQ_OPEN_ENERGY_1_ID,
                spaceId = "space-open-energy",
                acceptEvent = "ACCEPT",
                rejectEvent = "REJECT",
            ),
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
    )

    /**
     * Actionable Activity Briefing notifications including an open Poll in `Needs you`
     * (used by Activity Briefing demo/QA scenes while keeping `notifications()` at 4 items
     * for existing unit test fixtures).
     */
    fun briefingNotifications(): List<FfiAlkemioNotificationItem> = listOf(
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_POLL_1_ID,
            category = "post",
            kind = "poll",
            title = "Select Q2 Pilot Review Workshop Focus",
            body = "Sofia Lind opened a poll for Thursday's partner synthesis.",
            actorName = "Sofia Lind",
            actorAvatarMxc = null,
            actorAvatarMonogram = "SL",
            actorAvatarColorIndex = 4u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 120_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/q2-workshop-slot",
            documentTarget = null,
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_POLL_1_ID,
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
    ) + notifications()

    /**
     * Activity notifications showcasing grouped reply threads across all 4 briefing sections
     * (`Needs you`, `Moved`, `Still open`, `Earlier`) alongside ungrouped Polls & Invitations (`WP-M7-1d`).
     */
    fun groupedActivityNotifications(): List<FfiAlkemioNotificationItem> = listOf(
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_GRP_M1_ID,
            category = "post",
            kind = "mention",
            title = "Municipal Mobility Proposals",
            body = "Marcus Chen mentioned you: \"Can we lock the depot charging benchmarks today?\"",
            actorName = "Marcus Chen",
            actorAvatarMxc = null,
            actorAvatarMonogram = "MC",
            actorAvatarColorIndex = 1u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 120_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
            documentTarget = null,
            targetRoomId = "room-post-comments",
            targetMessageId = "disc-m1",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_CALLOUT_1_ID,
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_GRP_M2_ID,
            category = "post",
            kind = "reply",
            title = "Municipal Mobility Proposals",
            body = "Sofia Lind replied: \"Aligned Utrecht telemetry figures with Rotterdam's draft.\"",
            actorName = "Sofia Lind",
            actorAvatarMxc = null,
            actorAvatarMonogram = "SL",
            actorAvatarColorIndex = 4u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 240_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
            documentTarget = null,
            targetRoomId = "room-post-comments",
            targetMessageId = "disc-m2",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_CALLOUT_1_ID,
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_GRP_M3_ID,
            category = "post",
            kind = "comment",
            title = "Municipal Mobility Proposals",
            body = "Priya Patel commented: \"Added grid-interconnect lead times to the appendix.\"",
            actorName = "Priya Patel",
            actorAvatarMxc = null,
            actorAvatarMonogram = "PP",
            actorAvatarColorIndex = 2u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 360_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
            documentTarget = null,
            targetRoomId = "room-post-comments",
            targetMessageId = "disc-m2",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_CALLOUT_1_ID,
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_GRP_MV1_ID,
            category = "post",
            kind = "comment",
            title = "Q2 Regional Impact Budget",
            body = "Noah Becker commented on co-financing ratios.",
            actorName = "Noah Becker",
            actorAvatarMxc = null,
            actorAvatarMonogram = "NB",
            actorAvatarColorIndex = 5u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 1_200_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
            documentTarget = null,
            targetRoomId = "room-doc-discussion",
            targetMessageId = "disc-m1",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_DOC_OFFICE_1_ID,
            briefingSection = FfiActivityBriefingSection.MOVED,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_GRP_MV2_ID,
            category = "post",
            kind = "comment",
            title = "Q2 Regional Impact Budget",
            body = "Sofia Lind confirmed municipal match funding.",
            actorName = "Sofia Lind",
            actorAvatarMxc = null,
            actorAvatarMonogram = "SL",
            actorAvatarColorIndex = 4u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 1_500_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
            documentTarget = null,
            targetRoomId = "room-doc-discussion",
            targetMessageId = "disc-m2",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            targetPostId = DEMO_POST_DOC_OFFICE_1_ID,
            briefingSection = FfiActivityBriefingSection.MOVED,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_STILL_OPEN_ID,
            category = "SPACE_MEMBER",
            kind = "invitation_received",
            title = "European Cities Hub",
            body = "Priya Patel invited you to review the Q2 municipal decarbonisation annex.",
            actorName = "Priya Patel",
            actorAvatarMxc = null,
            actorAvatarMonogram = "PP",
            actorAvatarColorIndex = 2u,
            isRead = true,
            createdAtMs = BASE_TS_MS - 7_200_000L,
            browserUrl = "https://example.org/spaces/european-cities-hub",
            documentTarget = null,
            targetSpaceId = "space-cities-hub",
            targetSpaceName = "European Cities Hub",
            targetRequestId = DEMO_REQ_STILL_OPEN_ID,
            invitationAction = FfiInvitationAction(
                requestId = DEMO_REQ_STILL_OPEN_ID,
                spaceId = "space-cities-hub",
                acceptEvent = "ACCEPT",
                rejectEvent = "REJECT",
            ),
            briefingSection = FfiActivityBriefingSection.STILL_OPEN,
        ),
    ) + briefingNotifications()

    /**
     * Activity notifications showcasing Collabora Office & PDF native document cards (`WP-M7-1c`).
     */
    fun activityDocsNotifications(): List<FfiAlkemioNotificationItem> = listOf(
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_DOC_PDF_1_ID,
            category = "Document",
            kind = "mention",
            title = "Marcus Chen · Climate Lab Charter 2026.pdf",
            body = "Shared the updated municipal charter PDF for review before Thursday's vote: https://example.org/spaces/climate-lab/pdf/charter.pdf",
            actorName = "Marcus Chen",
            actorAvatarMxc = null,
            actorAvatarMonogram = "MC",
            actorAvatarColorIndex = 1u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 180_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/charter-pdf",
            documentTarget = FfiNotificationDocumentTarget(
                id = "doc-pdf-charter",
                kind = DocumentKind.PDF,
                title = "Climate Lab Charter 2026.pdf",
                url = "https://example.org/spaces/climate-lab/posts/charter-pdf",
                discussionRoomId = "room-doc-discussion",
            ),
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            briefingSection = FfiActivityBriefingSection.NEEDS_YOU,
        ),
        FfiAlkemioNotificationItem(
            id = DEMO_NOTIF_DOC_OFFICE_1_ID,
            category = "Document",
            kind = "post_published",
            title = "Sofia Lind · Q2 Regional Impact Budget.xlsx",
            body = "Updated city co-financing projections in Collabora Calc with Discussion attached.",
            actorName = "Sofia Lind",
            actorAvatarMxc = null,
            actorAvatarMonogram = "SL",
            actorAvatarColorIndex = 4u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 900_000L,
            browserUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
            documentTarget = FfiNotificationDocumentTarget(
                id = "doc-office-budget",
                kind = DocumentKind.OFFICE_SHEET,
                title = "Q2 Regional Impact Budget.xlsx",
                url = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
                discussionRoomId = "room-doc-discussion",
            ),
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            briefingSection = FfiActivityBriefingSection.MOVED,
        ),
    ) + notifications()

    private fun emptyAttrs(
        level: UInt? = null,
        start: Int? = null,
        language: String? = null,
        colspan: UInt? = null,
        rowspan: UInt? = null,
    ) = MemoAttributes(
        level = level,
        start = start,
        checked = null,
        language = language,
        src = null,
        alt = null,
        title = null,
        width = null,
        height = null,
        colspan = colspan,
        rowspan = rowspan,
        colwidth = emptyList(),
    )

    fun sampleMemoSnapshot(): MemoSnapshot {
        val p0 = "Climate Lab Policy Sprint — 2026 Brief"
        val p1 = "Align municipal decarbonisation benchmarks and partner procurement standards before Friday's stakeholder review."
        val p2 = "Key deliverables"
        val p3 = "Confirm off-peak depot charging tariffs across Rotterdam, Utrecht, and Ghent"
        val p4 = "Publish the shared municipal telemetry schema under EUPL-1.2"
        val p5 = "Rollout sequence"
        val p6 = "Validate substation interconnect lead times with local grid operators"
        val p7 = "Finalize joint Q2 municipal co-financing allocation tables"
        val p8 = "Circulate Stage 2 pilot review notes to partner city leads"
        val p9 = "Shared telemetry & checkpoints"
        val p10 = "Shared decisions stay grounded in real community workflows."
        val p11 = "Open telemetry schema v1.4 published for Rotterdam, Utrecht, and Ghent depots."
        // Include trailing `\n` matching Rust `alkemio-collab::memo::flow::append` (`flow.rs:243`).
        val flowText = listOf(p0, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11).joinToString("\n") + "\n"
        var pos = 0u
        fun para(
            idx: UInt,
            kind: MemoNodeKind,
            line: String,
            runs: List<MemoRun>,
            attrs: MemoAttributes = emptyAttrs(),
            list: List<MemoListLevel> = emptyList(),
            quoteDepth: UInt = 0u,
        ): MemoParagraph {
            val start = pos
            val end = pos + line.length.toUInt()
            pos = end + 1u
            return MemoParagraph(
                path = listOf(idx),
                kind = kind,
                attributes = attrs,
                start = start,
                end = end,
                list = list,
                showMarker = list.isNotEmpty(),
                quoteDepth = quoteDepth,
                runs = runs,
            )
        }
        fun run(text: String, marks: List<MemoMark> = emptyList()) = MemoRun(
            text = text,
            marks = marks,
            attachment = null,
            attributes = emptyAttrs(),
        )
        val paragraphs = listOf(
            para(0u, MemoNodeKind.HEADING, p0, listOf(run(p0)), emptyAttrs(level = 1u)),
            para(
                1u,
                MemoNodeKind.PARAGRAPH,
                p1,
                listOf(
                    run("Align municipal decarbonisation benchmarks and "),
                    run("partner procurement standards", listOf(MemoMark(MemoMarkKind.BOLD, null))),
                    run(" before Friday's "),
                    run("stakeholder review", listOf(MemoMark(MemoMarkKind.HIGHLIGHT, null))),
                    run("."),
                ),
            ),
            para(2u, MemoNodeKind.HEADING, p2, listOf(run(p2)), emptyAttrs(level = 2u)),
            para(
                3u,
                MemoNodeKind.PARAGRAPH,
                p3,
                listOf(run(p3)),
                list = listOf(MemoListLevel(MemoNodeKind.BULLET_LIST, 0u, 1, null)),
            ),
            para(
                4u,
                MemoNodeKind.PARAGRAPH,
                p4,
                listOf(run(p4)),
                list = listOf(MemoListLevel(MemoNodeKind.BULLET_LIST, 1u, 1, null)),
            ),
            para(5u, MemoNodeKind.HEADING, p5, listOf(run(p5)), emptyAttrs(level = 3u)),
            para(
                6u,
                MemoNodeKind.PARAGRAPH,
                p6,
                listOf(run(p6)),
                list = listOf(MemoListLevel(MemoNodeKind.ORDERED_LIST, 0u, 1, null)),
            ),
            para(
                7u,
                MemoNodeKind.PARAGRAPH,
                p7,
                listOf(run(p7)),
                list = listOf(MemoListLevel(MemoNodeKind.ORDERED_LIST, 1u, 1, null)),
            ),
            para(
                8u,
                MemoNodeKind.PARAGRAPH,
                p8,
                listOf(run(p8)),
                list = listOf(MemoListLevel(MemoNodeKind.ORDERED_LIST, 2u, 1, null)),
            ),
            para(9u, MemoNodeKind.HEADING, p9, listOf(run(p9)), emptyAttrs(level = 4u)),
            para(
                10u,
                MemoNodeKind.PARAGRAPH,
                p10,
                listOf(run(p10, listOf(MemoMark(MemoMarkKind.ITALIC, null)))),
                quoteDepth = 1u,
            ),
            para(11u, MemoNodeKind.CODE_BLOCK, p11, listOf(run(p11)), emptyAttrs(language = "bash")),
        )
        val tableValues = listOf(
            listOf("Milestone", "Owner", "Status"),
            listOf("Depot tariff alignment", "Marcus Chen", "Ready"),
            listOf("Telemetry schema v1.4", "Elena Novak", "In review"),
        )
        val tableCells = buildList {
            tableValues.forEachIndexed { r, rowVals ->
                rowVals.forEachIndexed { c, txt ->
                    add(
                        MemoCell(
                            path = listOf(12u, r.toUInt(), c.toUInt()),
                            row = r.toUInt(),
                            column = c.toUInt(),
                            header = r == 0,
                            attributes = emptyAttrs(colspan = 1u, rowspan = 1u),
                            flow = MemoFlow(
                                text = "$txt\n",
                                paragraphs = listOf(
                                    MemoParagraph(
                                        path = listOf(0u),
                                        kind = MemoNodeKind.PARAGRAPH,
                                        attributes = emptyAttrs(),
                                        start = 0u,
                                        end = txt.length.toUInt(),
                                        list = emptyList(),
                                        showMarker = false,
                                        quoteDepth = 0u,
                                        runs = listOf(run(txt)),
                                    ),
                                ),
                            ),
                        ),
                    )
                }
            }
        }
        val cursorOffset = flowText.indexOf("interconnect").coerceAtLeast(0).toUInt()
        val caretPt = MemoPoint(segment = 0u, cell = null, offset = cursorOffset)
        return MemoSnapshot(
            revision = 1u,
            segments = listOf(
                MemoSegment.Flow(MemoFlow(text = flowText, paragraphs = paragraphs)),
                MemoSegment.Table(path = listOf(12u), cells = tableCells),
            ),
            collaborators = listOf(
                Collaborator(
                    clientId = 4201u,
                    name = "Marcus Chen",
                    color = "#1D70B8",
                    selection = MemoSelection(anchor = caretPt, head = caretPt),
                ),
            ),
            canUndo = false,
            canRedo = false,
        )
    }

    fun sampleMemoState(
        documentId: String = "doc-memo-policy",
        title: String = "Climate Lab Policy Sprint",
        browserUrl: String? = "https://example.org/climate-lab/collaboration/policy-sprint",
    ): ActiveMemoState = ActiveMemoState(
        documentId = documentId,
        sessionId = "demo-memo-session-$documentId",
        title = title,
        contextLine = "Memo · Climate Lab",
        browserUrl = browserUrl,
        canRename = true,
        canDelete = true,
        status = CollabStatus(
            phase = CollabPhase.LIVE,
            save = CollabSaveState.SAVED,
            banner = null,
            editable = true,
            viewOnly = false,
            hasUnsavedEdits = false,
            users = 2u,
        ),
        snapshot = sampleMemoSnapshot(),
        isLoading = false,
    )

    fun sampleReaders(): List<FfiMessageReader> = listOf(
        FfiMessageReader(
            actorId = "demo-sofia",
            displayName = "Sofia Lind",
            avatarMxc = null,
            avatarMonogram = "SL",
            avatarColorIndex = 4u,
            readAtMs = BASE_TS_MS - 100_000L,
        ),
        FfiMessageReader(
            actorId = "demo-marcus",
            displayName = "Marcus Chen",
            avatarMxc = null,
            avatarMonogram = "MC",
            avatarColorIndex = 1u,
            readAtMs = BASE_TS_MS - 90_000L,
        ),
    )

    fun sampleReactors(): List<FfiReactionSender> = listOf(
        FfiReactionSender("👍", MY_ACTOR_ID, "Elena Vance", null, "EV", 0u, "r1", BASE_TS_MS - 350_000L),
        FfiReactionSender("👍", "demo-marcus", "Marcus Chen", null, "MC", 1u, "r2", BASE_TS_MS - 340_000L),
        FfiReactionSender("🚀", "demo-sofia", "Sofia Lind", null, "SL", 4u, "r3", BASE_TS_MS - 330_000L),
    )

    fun callParticipants(includeScreenShare: Boolean): List<CallParticipantSnapshot> = listOf(
        CallParticipantSnapshot(
            id = MY_ACTOR_ID,
            displayName = "Elena Vance",
            avatarMonogram = "EV",
            avatarColorIndex = 0u,
            isLocal = true,
            isSpeaking = false,
            isMuted = false,
            hasCamera = false,
            hasScreenShare = false,
        ),
        CallParticipantSnapshot(
            id = "demo-marcus",
            displayName = "Marcus Chen",
            avatarMonogram = "MC",
            avatarColorIndex = 1u,
            isLocal = false,
            isSpeaking = true,
            isMuted = false,
            hasCamera = false,
            hasScreenShare = includeScreenShare,
        ),
        CallParticipantSnapshot(
            id = "demo-sofia",
            displayName = "Sofia Lind",
            avatarMonogram = "SL",
            avatarColorIndex = 4u,
            isLocal = false,
            isSpeaking = false,
            isMuted = true,
            hasCamera = false,
            hasScreenShare = false,
        ),
        CallParticipantSnapshot(
            id = "demo-priya",
            displayName = "Priya Patel",
            avatarMonogram = "PP",
            avatarColorIndex = 2u,
            isLocal = false,
            isSpeaking = false,
            isMuted = false,
            hasCamera = false,
            hasScreenShare = false,
        ),
    )

    fun buildDemoState(
        scene: String? = null,
        appearanceOverride: FfiAppearancePreference? = null,
        demoImagePath: String? = null,
        demoPdfPath: String? = null,
    ): AlkemioUiState {
        val prefs = defaultPreferences().let {
            if (appearanceOverride != null) it.copy(appearance = appearanceOverride) else it
        }
        val demoRooms = rooms()
        val selectedRoomId = when (scene) {
            "phone-timeline",
            "phone-timeline-top",
            "phone-longpress",
            "phone-lightbox",
            "phone-thread",
            "tablet-medium",
            "tablet-wide",
            "tablet-activity-empty",
            "tablet-activity-detail-memo",
            "call-stage-grid",
            "call-stage-share",
            "call-minimized",
            "call-incoming",
            -> "room-design"
            else -> null
        }
        val selectedTab = when (scene) {
            "phone-spaces-switcher",
            "phone-space-lens",
            "phone-space-poll-selected",
            "phone-space-outline",
            "phone-space-review-comments",
            "phone-space-review-comments-peek",
            "phone-space-review-comments-full",
            "phone-space-composer",
            "phone-space-drafts",
            "phone-space-post-reactions",
            "phone-space-search",
            "phone-space-apply",
            "phone-forum",
            -> MobileRootTab.Spaces
            "phone-activity",
            "phone-activity-detail-space",
            "phone-activity-detail-office",
            "phone-activity-briefing",
            "phone-activity-docs",
            "phone-activity-grouped",
            "phone-activity-grouped-expanded",
            "phone-activity-earlier",
            -> MobileRootTab.Activity
            "phone-settings" -> MobileRootTab.Settings
            else -> MobileRootTab.Chats
        }
        val showTabletActivity = scene == "tablet-activity-empty" ||
            scene == "tablet-activity-detail-memo" ||
            scene == "tablet-activity-briefing" ||
            scene == "tablet-activity-docs" ||
            scene == "tablet-activity-docs-office" ||
            scene == "tablet-activity-grouped"
        val showTabletSpaces = scene == "tablet-spaces-switcher" ||
            scene == "tablet-space-lens" ||
            scene == "tablet-space-poll-selected" ||
            scene == "tablet-space-outline" ||
            scene == "tablet-space-review-comments" ||
            scene == "tablet-space-docked-memo" ||
            scene == "tablet-space-composer" ||
            scene == "tablet-space-drafts" ||
            scene == "tablet-space-post-reactions" ||
            scene == "tablet-space-search" ||
            scene == "tablet-space-apply" ||
            scene == "tablet-forum"
        val isSpacesDemoScene = selectedTab == MobileRootTab.Spaces || showTabletSpaces
        val effectivePrefs = if (isSpacesDemoScene) prefs.copy(experimentalSpacesEnabled = true) else prefs
        val selectedNotifId = when (scene) {
            "tablet-activity-detail-memo" -> DEMO_NOTIF_1_ID
            "tablet-activity-briefing" -> DEMO_NOTIF_POLL_1_ID
            "tablet-activity-grouped" -> DEMO_NOTIF_GRP_M1_ID
            "tablet-activity-docs" -> DEMO_NOTIF_DOC_PDF_1_ID
            "tablet-activity-docs-office",
            "phone-activity-detail-office",
            -> DEMO_NOTIF_DOC_OFFICE_1_ID
            "phone-activity-detail-space" -> DEMO_NOTIF_3_ID
            else -> null
        }
        val demoSpaces = spaces()
        val demoContinueWorking = continueWorkingItems()
        val activeSpaceId = when (scene) {
            "phone-space-lens",
            "tablet-space-lens",
            "phone-space-poll-selected",
            "tablet-space-poll-selected",
            "phone-space-outline",
            "tablet-space-outline",
            "phone-space-review-comments",
            "phone-space-review-comments-peek",
            "phone-space-review-comments-full",
            "tablet-space-review-comments",
            "tablet-space-docked-memo",
            "phone-space-composer",
            "tablet-space-composer",
            "phone-space-drafts",
            "tablet-space-drafts",
            "phone-space-post-reactions",
            "tablet-space-post-reactions",
            "phone-space-search",
            "tablet-space-search",
            "phone-space-apply",
            "tablet-space-apply",
            -> "space-climate-lab"
            else -> null
        }
        val activeSpaceDetail = activeSpaceId?.let { spaceDetail(it) }
        val activeSpacePosts = activeSpaceId?.let { spacePosts(it) } ?: emptyList()
        val activeSpaceMembers = activeSpaceId?.let { spaceMembers(it) } ?: emptyList()
        val activeSpacePost = when (scene) {
            "phone-space-review-comments",
            "phone-space-review-comments-peek",
            "phone-space-review-comments-full",
            "tablet-space-review-comments",
            "tablet-space-lens",
            "phone-space-post-reactions",
            "tablet-space-post-reactions",
            -> activeSpacePosts.firstOrNull { it.id == DEMO_POST_CALLOUT_1_ID }
            "phone-space-poll-selected",
            "tablet-space-poll-selected",
            -> activeSpacePosts.firstOrNull { it.id == DEMO_POST_POLL_1_ID }
            "tablet-space-docked-memo",
            -> activeSpacePosts.firstOrNull { it.id == "post-doc-memo-1" }
            "tablet-forum" -> platformForum().categories.firstOrNull()?.posts?.firstOrNull()
            else -> null
        }
        val reviewPost = if (scene == "phone-space-review-comments" ||
            scene == "phone-space-review-comments-peek" ||
            scene == "phone-space-review-comments-full" ||
            scene == "tablet-space-review-comments"
        ) {
            activeSpacePost
        } else {
            null
        }
        val pollDrafts = when (scene) {
            "phone-space-poll-selected",
            "tablet-space-poll-selected",
            -> mapOf(DEMO_POST_POLL_1_ID to setOf("opt-1", "opt-2"))
            "phone-activity-briefing",
            "tablet-activity-briefing",
            -> mapOf(DEMO_POST_POLL_1_ID to setOf("opt-1"))
            else -> emptyMap()
        }
        val demoDiscussion = when (scene) {
            "phone-space-review-comments",
            "phone-space-review-comments-peek",
            "phone-space-review-comments-full",
            "tablet-space-review-comments",
            -> ActiveDiscussionState(
                slot = ROOM_INTEREST_SLOT_MAIN,
                roomId = "room-resp-rotterdam",
                kind = FfiRoomKind.COMMENTS,
                title = "Rotterdam E-Bus Depot Charging Corridor",
                isConnecting = false,
                timeline = discussionTimeline("room-resp-rotterdam"),
                highlightedMessageId = "disc-m2",
                composerText = "",
                quotedExcerpt = "Prioritise e-bus charging corridors before winter.",
                canSend = true,
                canReact = true,
                ownerTag = "response",
            )
            "tablet-space-post-reactions",
            "tablet-forum",
            -> ActiveDiscussionState(
                slot = ROOM_INTEREST_SLOT_MAIN,
                roomId = "room-post-comments",
                kind = FfiRoomKind.COMMENTS,
                title = activeSpacePost?.title ?: "Municipal Mobility Proposals",
                isConnecting = false,
                timeline = discussionTimeline("room-post-comments"),
                highlightedMessageId = null,
                composerText = "",
                canSend = true,
                canReact = true,
                ownerTag = "post",
            )
            "tablet-space-docked-memo",
            -> ActiveDiscussionState(
                slot = ROOM_INTEREST_SLOT_MAIN,
                roomId = "room-doc-discussion",
                kind = FfiRoomKind.COMMENTS,
                title = "Climate Lab Policy Sprint",
                isConnecting = false,
                timeline = discussionTimeline("room-doc-discussion"),
                highlightedMessageId = null,
                composerText = "",
                canSend = true,
                canReact = true,
                ownerTag = "post",
            )
            "phone-wopi-office",
            "phone-wopi-office-discussion",
            "tablet-wopi-office",
            "phone-wopi-view-only",
            "tablet-wopi-view-only",
            -> ActiveDiscussionState(
                slot = wopiRoomInterestSlot("doc-office-budget"),
                roomId = "room-doc-discussion",
                kind = FfiRoomKind.COMMENTS,
                title = "Q2 Regional Impact Budget.xlsx",
                isConnecting = false,
                timeline = discussionTimeline("room-post-comments"),
                highlightedMessageId = "disc-m2",
                canSend = true,
                canReact = true,
                ownerTag = "wopi",
            )
            "phone-pdf-viewer",
            "phone-pdf-viewer-discussion",
            "tablet-pdf-viewer",
            -> ActiveDiscussionState(
                slot = pdfRoomInterestSlot("doc-pdf-charter"),
                roomId = "room-doc-discussion",
                kind = FfiRoomKind.COMMENTS,
                title = "Climate Lab Charter 2026.pdf",
                isConnecting = false,
                timeline = discussionTimeline("room-doc-discussion"),
                highlightedMessageId = "disc-m2",
                canSend = true,
                canReact = true,
                ownerTag = "pdf",
            )
            else -> null
        }
        val demoWopi = when (scene) {
            "phone-wopi-office",
            "phone-wopi-office-discussion",
            "tablet-wopi-office",
            -> ActiveWopiDocumentState(
                documentId = "doc-office-budget",
                title = "Q2 Regional Impact Budget.xlsx",
                docType = DocumentKind.OFFICE_SHEET,
                browserUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
                session = wopiSession(
                    documentId = "doc-office-budget",
                    title = "Q2 Regional Impact Budget.xlsx",
                    docType = DocumentKind.OFFICE_SHEET,
                    canEdit = true,
                ),
                isLoading = false,
                discussionRoomId = "room-doc-discussion",
                discussionTitle = "Q2 Regional Impact Budget.xlsx",
                showDiscussion = scene == "tablet-wopi-office" || scene == "phone-wopi-office-discussion",
                returnTitle = "Climate Lab",
            )
            "phone-wopi-view-only",
            "tablet-wopi-view-only",
            -> ActiveWopiDocumentState(
                documentId = "doc-office-budget",
                title = "Q2 Regional Impact Budget.xlsx",
                docType = DocumentKind.OFFICE_SHEET,
                browserUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
                session = wopiSession(
                    documentId = "doc-office-budget",
                    title = "Q2 Regional Impact Budget.xlsx",
                    docType = DocumentKind.OFFICE_SHEET,
                    canEdit = false,
                ),
                isLoading = false,
                discussionRoomId = "room-doc-discussion",
                discussionTitle = "Q2 Regional Impact Budget.xlsx",
                showDiscussion = false,
                returnTitle = "Climate Lab",
            )
            else -> null
        }
        val demoPdf = when (scene) {
            "phone-pdf-viewer",
            "phone-pdf-viewer-discussion",
            "tablet-pdf-viewer",
            -> ActivePdfDocumentState(
                documentId = "doc-pdf-charter",
                title = "Climate Lab Charter 2026.pdf",
                browserUrl = "https://example.org/spaces/climate-lab/posts/charter-pdf",
                cached = cachedPdfDocument(
                    documentId = "doc-pdf-charter",
                    title = "Climate Lab Charter 2026.pdf",
                    localPath = demoPdfPath ?: "/tmp/demo-charter-2026.pdf",
                ),
                isLoading = false,
                discussionRoomId = "room-doc-discussion",
                discussionTitle = "Climate Lab Charter 2026.pdf",
                showDiscussion = scene == "tablet-pdf-viewer" || scene == "phone-pdf-viewer-discussion",
                returnTitle = "Climate Lab",
            )
            else -> null
        }
        val inspectorMode = when (scene) {
            "tablet-wide" -> InspectorMode.RoomInfo
            "phone-thread" -> InspectorMode.Thread("demo-m2")
            else -> InspectorMode.None
        }
        val activeCall = when (scene) {
            "call-stage-grid" -> ActiveCallState(
                roomId = "room-design",
                roomTitle = "Product Design",
                callId = "demo-call-grid",
                joinToken = "demo-join",
                connectionState = FfiCallConnectionState.CONNECTED,
                stageExpanded = true,
                layoutMode = FfiCallLayoutMode.GRID,
                demoElapsedSecsOverride = 254L,
                isMicEnabled = true,
                isCameraEnabled = false,
                participants = callParticipants(includeScreenShare = false),
                availableAudioRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.Bluetooth),
                activeAudioRoute = CallAudioRoute.Speaker,
            )
            "call-stage-share", "call-stage-share-chat" -> ActiveCallState(
                roomId = "room-design",
                roomTitle = "Product Design",
                callId = "demo-call-share",
                joinToken = "demo-join",
                connectionState = FfiCallConnectionState.CONNECTED,
                stageExpanded = true,
                layoutMode = FfiCallLayoutMode.SHARE_FOCUS,
                demoElapsedSecsOverride = 512L,
                isMicEnabled = true,
                isCameraEnabled = false,
                sharingSourceTitle = "Marcus Chen's screen",
                participants = callParticipants(includeScreenShare = true),
                availableAudioRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.Bluetooth),
                activeAudioRoute = CallAudioRoute.Speaker,
            )
            "call-stage-phone-chat" -> ActiveCallState(
                roomId = "room-design",
                roomTitle = "Product Design",
                callId = "demo-call-chat",
                joinToken = "demo-join",
                connectionState = FfiCallConnectionState.CONNECTED,
                stageExpanded = true,
                layoutMode = FfiCallLayoutMode.GRID,
                demoElapsedSecsOverride = 318L,
                isMicEnabled = true,
                isCameraEnabled = false,
                participants = callParticipants(includeScreenShare = false),
                availableAudioRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.Bluetooth),
                activeAudioRoute = CallAudioRoute.Speaker,
            )
            "call-minimized" -> ActiveCallState(
                roomId = "room-design",
                roomTitle = "Product Design",
                callId = "demo-call-mini",
                joinToken = "demo-join",
                connectionState = FfiCallConnectionState.CONNECTED,
                stageExpanded = false,
                layoutMode = FfiCallLayoutMode.GRID,
                demoElapsedSecsOverride = 185L,
                isMicEnabled = true,
                isCameraEnabled = false,
                participants = callParticipants(includeScreenShare = false),
            )
            else -> null
        }
        val incomingCall = if (scene == "call-incoming") {
            IncomingCallRing(
                roomId = "room-sofia",
                roomTitle = "Sofia Lind",
                callerId = "demo-sofia",
                callerName = "Sofia Lind",
                callerAvatarColorIndex = 4u,
                callId = "demo-ring-1",
                isVideo = true,
                notificationEventId = "ev-ring-1",
                timestampMs = BASE_TS_MS,
                expiresAtMs = BASE_TS_MS + 60_000L,
            )
        } else {
            null
        }
        val notifications = when (scene) {
            "phone-activity-briefing",
            "tablet-activity-briefing",
            -> briefingNotifications()
            "phone-activity-grouped",
            "phone-activity-grouped-expanded",
            "phone-activity-earlier",
            "tablet-activity-grouped",
            -> groupedActivityNotifications()
            "phone-activity-docs",
            "phone-activity-detail-office",
            "tablet-activity-docs",
            "tablet-activity-docs-office",
            -> activityDocsNotifications()
            else -> notifications()
        }
        val activityPolls = if (scene == "phone-activity-briefing" ||
            scene == "tablet-activity-briefing" ||
            scene == "phone-activity-grouped" ||
            scene == "phone-activity-grouped-expanded" ||
            scene == "tablet-activity-grouped"
        ) {
            spacePosts("space-climate-lab")
                .filter { it.poll != null }
                .associateBy { it.id }
        } else {
            emptyMap()
        }
        val tl = selectedRoomId?.let { timeline(it) } ?: emptyList()
        val mediaCache = if (demoImagePath != null) mapOf(DEMO_IMAGE_MXC to demoImagePath) else emptyMap()
        val lightbox = if (scene == "phone-lightbox") {
            val imgItem = tl.firstOrNull { it.mediaKind == FfiMediaKind.IMAGE }
            if (imgItem != null) {
                MediaLightboxState(
                    items = listOf(imgItem),
                    currentIndex = 0,
                )
            } else {
                null
            }
        } else {
            null
        }
        return AlkemioUiState(
            sessionState = SessionState.SignedIn,
            syncStatus = FfiSyncStatus.Syncing,
            connectionConfig = AppConnectionConfig(),
            myProfile = myProfile(),
            accountPrivacySettings = defaultAccountPrivacy(),
            rooms = demoRooms,
            allNonArchivedRooms = demoRooms,
            chatFolders = folders(),
            selectedFolderId = "all",
            badgeSummary = FfiBadgeSummary(unreadChats = 2u, unreadMessages = 6u, mentions = 1u),
            effectiveBadgeCount = 6u,
            selectedRoomId = selectedRoomId,
            timeline = tl,
            roomMembers = roomMembers(),
            actorPresenceById = roomMembers().associate { it.actorId to it.presence },
            sharedContentCounts = sharedContentCounts(),
            sharedMediaItems = sharedContent("room-design", FfiSharedContentKind.MEDIA),
            sharedFileItems = sharedContent("room-design", FfiSharedContentKind.FILES),
            sharedLinkItems = sharedContent("room-design", FfiSharedContentKind.LINKS),
            urlPreviews = urlPreviews(),
            mediaPathCache = mediaCache,
            lightboxState = lightbox,
            initialLongPressItemId = if (scene == "phone-longpress") "demo-m3" else null,
            scrollToTopForPreview = scene == "phone-timeline-top",
            activeThreadRoot = if (scene == "phone-thread") tl.firstOrNull { it.id == "demo-m2" } else null,
            threadReplies = if (scene == "phone-thread") threadReplies("room-design", "demo-m2") else emptyList(),
            topReactionEmojis = listOf("👍", "❤️", "😂", "🔥", "👀", "🚀"),
            alkemioNotifications = notifications,
            alkemioNotificationsUnreadCount = notifications.count { !it.isRead }.toUInt(),
            selectedNotificationId = selectedNotifId,
            openMemos = if (scene == "phone-memo" || scene == "tablet-memo" || scene == "tablet-space-docked-memo") {
                mapOf("doc-memo-policy" to sampleMemoState())
            } else {
                emptyMap()
            },
            activePhoneMemoId = if (scene == "phone-memo" || scene == "tablet-memo") "doc-memo-policy" else null,
            dockedSpaceMemoId = if (scene == "tablet-space-docked-memo") "doc-memo-policy" else null,
            dockedSpaceMemoOwnerId = if (scene == "tablet-space-docked-memo") "post-doc-memo-1" else null,
            openBoards = when (scene) {
                "tablet-whiteboard-edit" -> mapOf("doc-board-system" to sampleBoardState(editable = true))
                "phone-whiteboard-viewer",
                "tablet-whiteboard-viewer",
                -> mapOf("doc-board-system" to sampleBoardState(editable = false))
                else -> emptyMap()
            },
            activePhoneBoardId = when (scene) {
                "tablet-whiteboard-edit",
                "phone-whiteboard-viewer",
                "tablet-whiteboard-viewer",
                -> "doc-board-system"
                else -> null
            },
            appPreferences = effectivePrefs,
            activeCompactTab = selectedTab,
            showTabletActivityFeed = showTabletActivity,
            showTabletSpaces = showTabletSpaces,
            showTabletSpacesSwitcher = scene == "tablet-spaces-switcher",
            inspectorMode = inspectorMode,
            spaces = demoSpaces,
            continueWorkingItems = demoContinueWorking,
            activeSpaceLensId = activeSpaceId,
            activeSpaceDetail = activeSpaceDetail,
            activeSpaceMembers = activeSpaceMembers,
            spacePosts = activeSpacePosts,
            showSpaceOutlineSheet = scene == "phone-space-outline" || scene == "tablet-space-outline",
            activeSpacePost = activeSpacePost,
            spaceReturnTarget = if (scene == "tablet-space-post-reactions") {
                SpaceReturnTarget(title = "Climate Lab", spaceId = "space-climate-lab")
            } else {
                null
            },
            reviewModeActive = reviewPost != null,
            reviewModeResponses = activeSpacePost?.let { postResponses(it.id) } ?: emptyList(),
            pollDraftSelections = pollDrafts,
            activeDiscussion = demoDiscussion,
            spacePostDrafts = if (scene == "phone-space-drafts" || scene == "tablet-space-drafts" || scene == "phone-space-composer" || scene == "tablet-space-composer") {
                samplePostDrafts()
            } else {
                emptyList()
            },
            postComposer = if (scene == "phone-space-composer" || scene == "tablet-space-composer") {
                PostComposerState(
                    mode = PostComposerMode.CREATE_POST,
                    draftId = "draft-1",
                    spaceId = "space-climate-lab",
                    parentId = "space-climate-lab",
                    parentTitle = "Climate Lab",
                    stageId = "stage-2",
                    kind = FfiPostDraftKind.TEXT,
                    title = "Q3 Substation Capacity Roadmap",
                    tagline = "Joint depot load-sharing proposal across partner municipalities.",
                    description = "Summarise peak off-peak tariff alignment before next week's partner vote.",
                    publishState = FfiPostDraftPublishState.FAILED,
                    lastError = "Network timeout while publishing — review and tap Retry publish.",
                    draftSavedNotice = true,
                )
            } else {
                null
            },
            watchedRoomIds = if (scene == "tablet-space-post-reactions" || scene == "tablet-forum") {
                setOf("room-post-comments")
            } else {
                emptySet()
            },
            alkemioSearch = if (scene == "phone-space-search" || scene == "tablet-space-search") {
                AlkemioSearchState(
                    visible = true,
                    queryText = "depot",
                    scope = AlkemioSearchScope.SPACE,
                    selectedCategory = null,
                    buckets = searchResults("depot", "space-climate-lab", null),
                    hasSearched = true,
                )
            } else {
                AlkemioSearchState()
            },
            spaceApplicationDialog = if (scene == "phone-space-apply" || scene == "tablet-space-apply") {
                SpaceApplicationDialogState(
                    spaceId = "space-open-energy",
                    spaceTitle = "Open Energy Transition",
                    form = sampleApplicationForm(),
                    answersByQuestion = mapOf(
                        sampleApplicationForm().questions[0].question to "Lead transit electrification planner for Rotterdam.",
                        sampleApplicationForm().questions[1].question to "Co-authoring open depot telemetry schemas.",
                    ),
                )
            } else {
                null
            },
            platformForum = platformForum(),
            showPlatformForum = scene == "phone-forum" || scene == "tablet-forum",
            activeForumCategoryId = platformForum().categories.firstOrNull()?.id,
            showPhoneDiscussionSheet = scene == "phone-space-review-comments" ||
                scene == "phone-space-review-comments-peek" ||
                scene == "phone-space-review-comments-full" ||
                scene == "phone-wopi-office-discussion" ||
                scene == "phone-pdf-viewer-discussion",
            phoneDiscussionDetentIndex = when (scene) {
                "phone-space-review-comments-peek" -> 0
                "phone-space-review-comments-full" -> 2
                else -> 1
            },
            activityQueueActive = selectedNotifId != null && notifications.any {
                it.id == selectedNotifId &&
                    !it.isRead &&
                    it.briefingSection == FfiActivityBriefingSection.NEEDS_YOU
            },
            showActivityEarlierScreen = scene == "phone-activity-earlier",
            activityPollsByPostId = activityPolls,
            expandedActivityGroupIds = when (scene) {
                "phone-activity-grouped-expanded",
                "tablet-activity-grouped",
                -> setOf("needsyou:$DEMO_POST_CALLOUT_1_ID")
                else -> emptySet()
            },
            activeWopiDocument = demoWopi,
            activePdfDocument = demoPdf,
            activeCall = activeCall,
            isCallChatVisible = scene == "call-stage-share-chat" || scene == "call-stage-phone-chat",
            callRoomTimeline = if (activeCall != null) timeline(activeCall.roomId) else emptyList(),
            callRoomUnreadCount = if (scene == "call-stage-share") 2 else 0,
            incomingCall = incomingCall,
            isDemoMode = true,
        )
    }

    fun spaces(): List<FfiSpaceSummary> = listOf(
        FfiSpaceSummary(
            id = "space-climate-lab",
            parentId = "space-eu-hub",
            parentTitle = "European Cities Hub",
            handle = "climate-lab",
            displayName = "Climate Lab",
            tagline = "Co-designing municipal decarbonisation pilots across partner cities.",
            url = "https://example.org/spaces/climate-lab",
            kind = FfiSpaceKind.SPACE,
            status = FfiSpaceStatus.ACTIVE,
            depth = 1u,
            audience = FfiSpaceAudience.REGISTERED,
            memberCount = 42u,
            currentStageName = "Stage 2 · Pilot Review",
            avatarMonogram = "CL",
            avatarColorIndex = 2u,
            isPinnedLocal = true,
            lastParticipatedAtMs = BASE_TS_MS - 600_000L,
        ),
        FfiSpaceSummary(
            id = "space-open-energy",
            parentId = null,
            parentTitle = null,
            handle = "open-energy",
            displayName = "Open Energy Transition",
            tagline = "Shared grid models, tariff research, and community microgrid kits.",
            url = "https://example.org/spaces/open-energy",
            kind = FfiSpaceKind.SPACE,
            status = FfiSpaceStatus.ACTIVE,
            depth = 0u,
            audience = FfiSpaceAudience.PUBLIC,
            memberCount = 118u,
            currentStageName = "Discovery",
            avatarMonogram = "OE",
            avatarColorIndex = 5u,
            isPinnedLocal = true,
            lastParticipatedAtMs = BASE_TS_MS - 3_600_000L,
        ),
        FfiSpaceSummary(
            id = "space-mobility-sub",
            parentId = "space-climate-lab",
            parentTitle = "Climate Lab",
            handle = "urban-mobility",
            displayName = "Urban Mobility Working Group",
            tagline = "E-bus corridors and bike lane telemetry.",
            url = "https://example.org/spaces/urban-mobility",
            kind = FfiSpaceKind.SPACE,
            status = FfiSpaceStatus.ACTIVE,
            depth = 2u,
            audience = FfiSpaceAudience.RESTRICTED,
            memberCount = 19u,
            currentStageName = "Field Trials",
            avatarMonogram = "UM",
            avatarColorIndex = 0u,
            isPinnedLocal = false,
            lastParticipatedAtMs = BASE_TS_MS - 86_400_000L,
        ),
    )

    fun continueWorkingItems(): List<FfiContinueWorkingItem> = listOf(
        FfiContinueWorkingItem(
            objectId = "doc-office-budget",
            kind = FfiWorkObjectKind.OFFICE_DOC,
            title = "Q2 Regional Impact Budget.xlsx",
            spaceId = "space-climate-lab",
            spaceTitle = "Climate Lab",
            isLocalDraft = false,
            touchedAtMs = BASE_TS_MS - 180_000L,
        ),
        FfiContinueWorkingItem(
            objectId = "doc-pdf-charter",
            kind = FfiWorkObjectKind.PDF,
            title = "Climate Lab Charter 2026.pdf",
            spaceId = "space-climate-lab",
            spaceTitle = "Climate Lab",
            isLocalDraft = false,
            touchedAtMs = BASE_TS_MS - 420_000L,
        ),
        FfiContinueWorkingItem(
            objectId = DEMO_POST_CALLOUT_1_ID,
            kind = FfiWorkObjectKind.POST,
            title = "Municipal Mobility Proposals",
            spaceId = "space-climate-lab",
            spaceTitle = "Climate Lab",
            isLocalDraft = false,
            touchedAtMs = BASE_TS_MS - 900_000L,
        ),
        FfiContinueWorkingItem(
            objectId = "doc-memo-policy",
            kind = FfiWorkObjectKind.MEMO,
            title = "Climate Lab Policy Sprint",
            spaceId = "space-climate-lab",
            spaceTitle = "Climate Lab",
            isLocalDraft = false,
            touchedAtMs = BASE_TS_MS - 3_200_000L,
        ),
    )

    fun spaceDetail(spaceId: String): FfiSpaceDetail {
        val summary = spaces().firstOrNull { it.id == spaceId } ?: spaces().first()
        return FfiSpaceDetail(
            summary = summary,
            description = summary.tagline ?: "Collaborative community workspace.",
            tags = listOf("Climate", "Policy", "Pilots"),
            stages = listOf(
                FfiSpaceStage(
                    id = "stage-1",
                    name = "Stage 1 · Framing",
                    description = "Collect problem briefs and baselines.",
                    sortOrder = 1,
                    isCurrent = false,
                    isHidden = false,
                ),
                FfiSpaceStage(
                    id = "stage-2",
                    name = "Stage 2 · Pilot Review",
                    description = "Review municipal proposals and align Q2 budgets.",
                    sortOrder = 2,
                    isCurrent = true,
                    isHidden = false,
                ),
                FfiSpaceStage(
                    id = "stage-hidden",
                    name = "Internal Archive",
                    description = null,
                    sortOrder = 3,
                    isCurrent = false,
                    isHidden = true,
                ),
            ),
            currentStageId = "stage-2",
            subspaces = spaces().filter { it.parentId == summary.id },
            leads = listOf(
                FfiSpaceActorSummary(
                    id = "actor-marcus",
                    displayName = "Marcus Chen",
                    handle = "marcus",
                    actorType = "USER",
                    avatarMxc = null,
                    avatarMonogram = "MC",
                    avatarColorIndex = 1u,
                ),
                FfiSpaceActorSummary(
                    id = "actor-sofia",
                    displayName = "Sofia Lind",
                    handle = "sofia",
                    actorType = "USER",
                    avatarMxc = null,
                    avatarMonogram = "SL",
                    avatarColorIndex = 4u,
                ),
            ),
            host = null,
            videoCallUrl = "https://meet.example.org/climate-lab-sync",
            updatesRoomId = "room-space-updates",
            membership = FfiSpaceMembershipSummary(
                status = if (spaceId == "space-open-energy") FfiSpaceMembershipStatus.NONE else FfiSpaceMembershipStatus.MEMBER,
                roles = if (spaceId == "space-open-energy") emptyList() else listOf("Contributor"),
                requestId = null,
                requestAvailableEvents = emptyList(),
                wouldJoin = if (spaceId == "space-open-energy") {
                    listOf(
                        FfiJoiningSpacePreview(
                            displayName = "European Cities Hub",
                            url = "https://example.org/spaces/eu-hub",
                        ),
                    )
                } else {
                    emptyList()
                },
            ),
            can = FfiSpaceCan(
                read = true,
                update = false,
                createPost = true,
                createEvent = true,
                createDocument = true,
                invite = true,
                readActivity = true,
                join = spaceId == "space-open-energy",
                apply = spaceId != "space-climate-lab",
            ),
            applicationForm = sampleApplicationForm(),
        )
    }

    fun sampleApplicationForm(): FfiSpaceApplicationForm = FfiSpaceApplicationForm(
        messageMaxLength = 1000u,
        description = "Tell the Space leads about your municipal work and how you'd like to contribute.",
        questions = listOf(
            FfiSpaceApplicationQuestion(
                question = "What city or working group are you representing?",
                required = true,
                maxLength = 240u,
                sortOrder = 1.0,
                explanation = "Helps leads connect you with the right stage working group.",
            ),
            FfiSpaceApplicationQuestion(
                question = "Which pilot deliverables do you plan to contribute to?",
                required = false,
                maxLength = 400u,
                sortOrder = 2.0,
                explanation = "Optional summary of your focus areas or shared datasets.",
            ),
        ),
    )

    fun samplePostDrafts(): List<FfiSpacePostDraft> = listOf(
        FfiSpacePostDraft(
            id = "draft-1",
            spaceId = "space-climate-lab",
            parentId = "space-climate-lab",
            parentIsPost = false,
            stageId = "stage-2",
            kind = FfiPostDraftKind.TEXT,
            title = "Q3 Substation Capacity Roadmap",
            tagline = "Joint depot load-sharing proposal across partner municipalities.",
            description = "Summarise peak off-peak tariff alignment before next week's partner vote.",
            linkUrl = null,
            initialMarkdown = null,
            tags = listOf("Grid", "Q3"),
            commentsEnabled = true,
            publishImmediately = true,
            notifyMembers = true,
            publishState = FfiPostDraftPublishState.FAILED,
            lastError = "Network timeout while publishing — review and tap Retry publish.",
            createdAtMs = BASE_TS_MS - 900_000L,
            updatedAtMs = BASE_TS_MS - 300_000L,
        ),
        FfiSpacePostDraft(
            id = "draft-2",
            spaceId = "space-climate-lab",
            parentId = "space-climate-lab",
            parentIsPost = false,
            stageId = "stage-2",
            kind = FfiPostDraftKind.MEMO,
            title = "Ghent Depot Tariff Annex",
            tagline = "Draft collaborative memo for off-peak bus charging benchmarks.",
            description = null,
            linkUrl = null,
            initialMarkdown = "# Ghent Depot Tariff Annex\nDraft notes for Stage 2 review.",
            tags = listOf("Memo"),
            commentsEnabled = true,
            publishImmediately = true,
            notifyMembers = false,
            publishState = FfiPostDraftPublishState.DRAFT,
            lastError = null,
            createdAtMs = BASE_TS_MS - 1_800_000L,
            updatedAtMs = BASE_TS_MS - 600_000L,
        ),
    )

    fun searchResults(
        query: String,
        scopeSpaceId: String?,
        category: String?,
    ): List<FfiAlkemioSearchBucket> {
        val q = query.trim().lowercase()
        val framingHits = listOf(
            FfiAlkemioSearchHit(
                id = DEMO_POST_CALLOUT_1_ID,
                entityType = "CALLOUT",
                title = "Municipal Mobility Proposals",
                snippet = "Depot charging corridors and protected commuter cycle lanes for Q2.",
                url = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
                scoreMillis = 960u,
                matchedFields = listOf("title", "description"),
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = null,
                parentPostTitle = null,
                documentKind = null,
                roomId = "room-post-comments",
            ),
            FfiAlkemioSearchHit(
                id = "post-grid-criteria-1",
                entityType = "POST",
                title = "Depot Grid-Interconnect Criteria",
                snippet = "Technical checklist for substation capacity and off-peak tariff alignment.",
                url = "https://example.org/spaces/climate-lab/posts/depot-grid-interconnect-criteria",
                scoreMillis = 910u,
                matchedFields = listOf("title", "tagline"),
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = null,
                parentPostTitle = null,
                documentKind = null,
                roomId = "room-post-comments",
            ),
        )
        val docHits = listOf(
            FfiAlkemioSearchHit(
                id = "doc-memo-policy",
                entityType = "MEMO",
                title = "Climate Lab Policy Sprint",
                snippet = "Depot tariff alignment and shared municipal telemetry schema v1.4.",
                url = "https://example.org/climate-lab/collaboration/policy-sprint",
                scoreMillis = 880u,
                matchedFields = listOf("title", "body"),
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = "post-doc-memo-1",
                parentPostTitle = "Climate Lab Policy Sprint",
                documentKind = DocumentKind.MEMO,
                roomId = "room-doc-discussion",
            ),
            FfiAlkemioSearchHit(
                id = "doc-office-budget",
                entityType = "COLLABORA_DOCUMENT",
                title = "Q2 Regional Impact Budget.xlsx",
                snippet = "Municipal depot co-financing allocations across 18 transit corridors.",
                url = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
                scoreMillis = 840u,
                matchedFields = listOf("title"),
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = DEMO_POST_DOC_OFFICE_1_ID,
                parentPostTitle = "Q2 Regional Impact Budget",
                documentKind = DocumentKind.OFFICE_SHEET,
                roomId = "room-doc-discussion",
            ),
        )
        val spaceHits = listOf(
            FfiAlkemioSearchHit(
                id = "space-open-energy",
                entityType = "SPACE",
                title = "Open Energy Transition",
                snippet = "Shared grid models, tariff research, and community microgrid kits.",
                url = "https://example.org/spaces/open-energy",
                scoreMillis = 790u,
                matchedFields = listOf("title", "tagline"),
                spaceId = "space-open-energy",
                spaceTitle = "Open Energy Transition",
                parentPostId = null,
                parentPostTitle = null,
                documentKind = null,
                roomId = null,
            ),
        )
        val rawBuckets = listOf(
            FfiAlkemioSearchBucket("FRAMINGS", framingHits.size.toUInt(), null, framingHits),
            FfiAlkemioSearchBucket("COLLABORATION_TOOLS", docHits.size.toUInt(), "cursor-docs-2", docHits),
            FfiAlkemioSearchBucket("SPACES", spaceHits.size.toUInt(), null, spaceHits),
        )
        return rawBuckets.mapNotNull { bucket ->
            if (category != null && !bucket.category.equals(category, ignoreCase = true)) return@mapNotNull null
            val matched = bucket.hits.filter { hit ->
                (scopeSpaceId == null || hit.spaceId == scopeSpaceId) &&
                    (q.isEmpty() || hit.title.lowercase().contains(q) || (hit.snippet?.lowercase()?.contains(q) == true))
            }
            if (matched.isEmpty()) null else bucket.copy(total = matched.size.toUInt(), hits = matched)
        }
    }

    fun platformForum(): FfiForumView {
        val lead = FfiSpaceActorSummary("actor-marcus", "Marcus Chen", "marcus", "USER", null, "MC", 1u)
        val sofia = FfiSpaceActorSummary("actor-sofia", "Sofia Lind", "sofia", "USER", null, "SL", 4u)
        val forumCan = FfiPostCan(true, true, false, false, false, true, true, false, true)
        return FfiForumView(
            id = "forum-platform-1",
            canRead = true,
            categories = listOf(
                FfiForumCategoryView(
                    id = "forum-cat-general",
                    handle = "general",
                    title = "General Discussions",
                    archived = false,
                    canCreatePost = true,
                    posts = listOf(
                        FfiPostItem(
                            id = "forum-post-1",
                            spaceId = "forum-platform-1",
                            spaceTitle = "Forum",
                            parentPostId = null,
                            stageId = null,
                            stageName = null,
                            handle = "welcome-partner-cities",
                            url = "https://example.org/forum/welcome-partner-cities",
                            title = "Q2 Cross-City Partner Synthesis Priorities",
                            tagline = "Share topics for the open cross-hub quarterly exchange.",
                            description = "Drop your city's top two decarbonisation coordination questions so leads can structure next Thursday's open synthesis call.",
                            tags = listOf("Forum", "Q2"),
                            sortOrder = 1,
                            status = FfiPostStatus.PUBLISHED,
                            contentKind = FfiPostContentKind.TEXT,
                            responseKind = null,
                            responseCount = 0u,
                            commentsEnabled = true,
                            author = lead,
                            createdAtMs = BASE_TS_MS - 14_400_000L,
                            updatedAtMs = BASE_TS_MS - 3_600_000L,
                            reactionTotal = 5u,
                            myReactionEmoji = "👍",
                            room = FfiPostRoomRef("room-post-comments", FfiRoomKind.COMMENTS, 2u, BASE_TS_MS - 1_200_000L, true, true),
                            can = forumCan,
                            document = null,
                            poll = null,
                            event = null,
                            link = null,
                            gallery = emptyList(),
                            curatedContributors = emptyList(),
                            curatedSpaces = emptyList(),
                            reactionEmojis = listOf("👍", "💡"),
                            allowedReactionEmojis = listOf("👍", "❤️", "🎉", "💡", "👏"),
                        ),
                        FfiPostItem(
                            id = "forum-post-2",
                            spaceId = "forum-platform-1",
                            spaceTitle = "Forum",
                            parentPostId = null,
                            stageId = null,
                            stageName = null,
                            handle = "open-telemetry-schema-v1-4",
                            url = "https://example.org/forum/open-telemetry-schema-v1-4",
                            title = "Open Telemetry Schema v1.4 Adoption Notes",
                            tagline = "Feedback from Rotterdam, Utrecht, and Ghent depot deployments.",
                            description = "All three pilot cities have validated the EUPL-1.2 JSON schema for off-peak bus depot load reporting.",
                            tags = listOf("Telemetry"),
                            sortOrder = 2,
                            status = FfiPostStatus.PUBLISHED,
                            contentKind = FfiPostContentKind.TEXT,
                            responseKind = null,
                            responseCount = 0u,
                            commentsEnabled = true,
                            author = sofia,
                            createdAtMs = BASE_TS_MS - 28_800_000L,
                            updatedAtMs = BASE_TS_MS - 7_200_000L,
                            reactionTotal = 3u,
                            myReactionEmoji = null,
                            room = FfiPostRoomRef("room-doc-discussion", FfiRoomKind.COMMENTS, 2u, BASE_TS_MS - 2_400_000L, true, true),
                            can = forumCan,
                            document = null,
                            poll = null,
                            event = null,
                            link = null,
                            gallery = emptyList(),
                            curatedContributors = emptyList(),
                            curatedSpaces = emptyList(),
                            reactionEmojis = listOf("🎉"),
                            allowedReactionEmojis = listOf("👍", "❤️", "🎉", "💡", "👏"),
                        ),
                    ),
                ),
                FfiForumCategoryView(
                    id = "forum-cat-standards",
                    handle = "transit-standards",
                    title = "Transit Standards",
                    archived = false,
                    canCreatePost = true,
                    posts = emptyList(),
                ),
            ),
        )
    }

    fun spacePosts(spaceId: String): List<FfiPostItem> {
        val lead = FfiSpaceActorSummary(
            id = "actor-marcus",
            displayName = "Marcus Chen",
            handle = "marcus",
            actorType = "USER",
            avatarMxc = null,
            avatarMonogram = "MC",
            avatarColorIndex = 1u,
        )
        val sofia = FfiSpaceActorSummary(
            id = "actor-sofia",
            displayName = "Sofia Lind",
            handle = "sofia",
            actorType = "USER",
            avatarMxc = null,
            avatarMonogram = "SL",
            avatarColorIndex = 4u,
        )
        val defaultCan = FfiPostCan(
            read = true,
            update = true,
            delete = true,
            respond = true,
            readAllResponses = true,
            comment = true,
            react = true,
            vote = true,
            publish = true,
        )
        return listOf(
            FfiPostItem(
                id = DEMO_POST_POLL_1_ID,
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "q2-workshop-slot",
                url = "https://example.org/spaces/climate-lab/posts/q2-workshop-slot",
                title = "Select Q2 Pilot Review Workshop Focus",
                tagline = "Pick up to two topics for Thursday's partner synthesis.",
                description = "Your votes set the agenda for the 90-minute cross-city workshop.",
                tags = listOf("Workshop", "Q2"),
                sortOrder = 1,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.POLL,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = sofia,
                createdAtMs = BASE_TS_MS - 7_200_000L,
                updatedAtMs = BASE_TS_MS - 1_800_000L,
                reactionTotal = 6u,
                myReactionEmoji = "👍",
                room = FfiPostRoomRef(
                    id = "room-post-comments",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 3u,
                    lastMessageAtMs = BASE_TS_MS - 1_200_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = null,
                poll = FfiPollContentView(
                    question = "Which topics should lead Thursday's review?",
                    status = FfiPollStatus.OPEN,
                    deadlineMs = BASE_TS_MS + 86_400_000L,
                    options = listOf(
                        FfiPollOptionItem("opt-1", "E-bus depot charging roadmap", 1, 14u, 48u, false),
                        FfiPollOptionItem("opt-2", "Shared municipal procurement pack", 2, 10u, 34u, false),
                        FfiPollOptionItem("opt-3", "Open telemetry sensor standards", 3, 5u, 18u, false),
                    ),
                    totalVotes = 29u,
                    myVotes = emptyList(),
                    allowsMultiple = true,
                    minChoices = 1u,
                    maxChoices = 2u,
                ),
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = DEMO_POST_CALLOUT_1_ID,
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "municipal-mobility-proposals",
                url = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
                title = "Municipal Mobility Proposals",
                tagline = "Open callout for city pilot submissions ahead of the Q2 funding committee.",
                description = "Review each city proposal and quote key recommendations into Discussion.",
                tags = listOf("Callout", "Mobility"),
                sortOrder = 2,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.CTA,
                responseKind = "Proposal",
                responseCount = 2u,
                commentsEnabled = true,
                author = lead,
                createdAtMs = BASE_TS_MS - 14_400_000L,
                updatedAtMs = BASE_TS_MS - 3_600_000L,
                reactionTotal = 9u,
                myReactionEmoji = "👍",
                room = FfiPostRoomRef(
                    id = "room-post-comments",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 4u,
                    lastMessageAtMs = BASE_TS_MS - 900_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = null,
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
                reactionEmojis = listOf("👍", "💡"),
                allowedReactionEmojis = listOf("👍", "❤️", "🎉", "💡", "👏"),
                availableEvents = listOf("archive"),
            ),
            FfiPostItem(
                id = DEMO_POST_DOC_OFFICE_1_ID,
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "q2-regional-impact-budget",
                url = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget",
                title = "Q2 Regional Impact Budget",
                tagline = "Live Collabora spreadsheet tracking city allocations and co-financing.",
                description = "Open directly in the isolated Collabora Office sheet with Discussion alongside.",
                tags = listOf("Budget", "Docs"),
                sortOrder = 3,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.DOCUMENT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = lead,
                createdAtMs = BASE_TS_MS - 28_800_000L,
                updatedAtMs = BASE_TS_MS - 4_200_000L,
                reactionTotal = 4u,
                myReactionEmoji = null,
                room = FfiPostRoomRef(
                    id = "room-doc-discussion",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 2u,
                    lastMessageAtMs = BASE_TS_MS - 2_000_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = FfiSpaceDocumentSummary(
                    id = "doc-office-budget",
                    docType = DocumentKind.OFFICE_SHEET,
                    engine = "collabora",
                    title = "Q2 Regional Impact Budget.xlsx",
                    url = "https://office.example.org/browser/dist/cool.html?WOPISrc=https://example.org/wopi/files/doc-office-budget",
                    previewUrl = null,
                    canRead = true,
                    canEdit = true,
                    updatedAtMs = BASE_TS_MS - 4_200_000L,
                ),
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = "post-doc-memo-1",
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "climate-lab-policy-sprint",
                url = "https://example.org/spaces/climate-lab/posts/climate-lab-policy-sprint",
                title = "Climate Lab Policy Sprint",
                tagline = "Shared collaborative Memo capturing 2026 municipal decarbonisation criteria.",
                description = "Dock directly beside this Space workbench or pop out into a dedicated window.",
                tags = listOf("Policy", "Memo"),
                sortOrder = 4,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.DOCUMENT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = sofia,
                createdAtMs = BASE_TS_MS - 32_000_000L,
                updatedAtMs = BASE_TS_MS - 5_400_000L,
                reactionTotal = 5u,
                myReactionEmoji = null,
                room = FfiPostRoomRef(
                    id = "room-doc-discussion",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 2u,
                    lastMessageAtMs = BASE_TS_MS - 1_500_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = FfiSpaceDocumentSummary(
                    id = "doc-memo-policy",
                    docType = DocumentKind.MEMO,
                    engine = "yjs",
                    title = "Climate Lab Policy Sprint",
                    url = "https://example.org/climate-lab/collaboration/policy-sprint",
                    previewUrl = null,
                    canRead = true,
                    canEdit = true,
                    updatedAtMs = BASE_TS_MS - 5_400_000L,
                ),
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = "post-doc-pdf-1",
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "climate-lab-charter-2026",
                url = "https://example.org/spaces/climate-lab/posts/charter-pdf",
                title = "Climate Lab Charter 2026",
                tagline = "Signed municipal decarbonisation milestones and shared technical annexes.",
                description = "Read the 2026 Charter PDF and leave review notes in attached Discussion.",
                tags = listOf("Charter", "PDF"),
                sortOrder = 5,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.DOCUMENT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = lead,
                createdAtMs = BASE_TS_MS - 38_000_000L,
                updatedAtMs = BASE_TS_MS - 7_200_000L,
                reactionTotal = 7u,
                myReactionEmoji = null,
                room = FfiPostRoomRef(
                    id = "room-doc-discussion",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 2u,
                    lastMessageAtMs = BASE_TS_MS - 3_600_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = FfiSpaceDocumentSummary(
                    id = "doc-pdf-charter",
                    docType = DocumentKind.PDF,
                    engine = "pdf",
                    title = "Climate Lab Charter 2026.pdf",
                    url = "https://example.org/spaces/climate-lab/posts/charter-pdf",
                    previewUrl = null,
                    canRead = true,
                    canEdit = false,
                    updatedAtMs = BASE_TS_MS - 7_200_000L,
                ),
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = "post-grid-criteria-1",
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "depot-grid-interconnect-criteria",
                url = "https://example.org/spaces/climate-lab/posts/depot-grid-interconnect-criteria",
                title = "Depot Grid-Interconnect Criteria",
                tagline = "Technical checklist for sub-station capacity and off-peak tariff alignment.",
                description = "Shared criteria across 18 articulated e-bus corridors ahead of Stage 3 procurement.",
                tags = listOf("Grid", "Criteria"),
                sortOrder = 6,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.TEXT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = sofia,
                createdAtMs = BASE_TS_MS - 44_000_000L,
                updatedAtMs = BASE_TS_MS - 9_600_000L,
                reactionTotal = 4u,
                myReactionEmoji = null,
                room = FfiPostRoomRef(
                    id = "room-post-comments",
                    kind = FfiRoomKind.COMMENTS,
                    messageCount = 1u,
                    lastMessageAtMs = BASE_TS_MS - 4_800_000L,
                    canCreateMessage = true,
                    canReact = true,
                ),
                can = defaultCan,
                document = null,
                poll = null,
                event = null,
                link = FfiLinkContentView(
                    url = "https://example.org/climate-lab/grid-interconnect",
                    title = "Municipal Grid-Interconnect Technical Standard",
                    description = "EUPL-1.2 reference annex for partner transit authorities.",
                ),
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = "post-event-1",
                spaceId = spaceId,
                spaceTitle = "Climate Lab",
                parentPostId = null,
                stageId = "stage-1",
                stageName = "Stage 1 · Framing",
                handle = "spring-townhall",
                url = "https://example.org/spaces/climate-lab/posts/spring-townhall",
                title = "Spring Partner Synthesis Session",
                tagline = "Cross-working-group review of stage deliverables.",
                description = null,
                tags = listOf("Event"),
                sortOrder = 4,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.EVENT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = false,
                author = sofia,
                createdAtMs = BASE_TS_MS - 50_000_000L,
                updatedAtMs = BASE_TS_MS - 12_000_000L,
                reactionTotal = 3u,
                myReactionEmoji = null,
                room = null,
                can = defaultCan,
                document = null,
                poll = null,
                event = FfiEventContentView(
                    startsAt = "Thu 14:00 CET",
                    endsAt = "15:30 CET",
                    startsOn = "2026-05-14",
                    endsOn = "2026-05-14",
                    allDay = false,
                    timezone = "Europe/Amsterdam",
                    location = "Online · External meeting link",
                    eventType = "Workshop",
                ),
                link = FfiLinkContentView(
                    url = "https://example.org/climate-lab/briefing",
                    title = "Read the 2026 Municipal Synthesis Brief",
                    description = "Summary of partner city baselines and funding criteria.",
                ),
                gallery = emptyList(),
                curatedContributors = listOf(lead, sofia),
                curatedSpaces = spaces().filter { it.id != spaceId }.take(1),
            ),
        )
    }

    fun postResponses(postId: String): List<FfiPostItem> {
        val priya = FfiSpaceActorSummary(
            id = "actor-priya",
            displayName = "Priya Patel",
            handle = "priya",
            actorType = "USER",
            avatarMxc = null,
            avatarMonogram = "PP",
            avatarColorIndex = 2u,
        )
        val noah = FfiSpaceActorSummary(
            id = "actor-noah",
            displayName = "Noah Becker",
            handle = "noah",
            actorType = "USER",
            avatarMxc = null,
            avatarMonogram = "NB",
            avatarColorIndex = 5u,
        )
        val can = FfiPostCan(true, false, false, false, true, true, true, false)
        return listOf(
            FfiPostItem(
                id = "resp-1",
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = postId,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "rotterdam-ebus",
                url = null,
                title = "Rotterdam E-Bus Depot Charging Corridor",
                tagline = "Prioritise e-bus charging corridors before winter.",
                description = "Prioritise e-bus charging corridors before winter by co-locating rapid chargers with municipal solar canopies. Estimated 34% peak-load reduction across 18 articulated routes.",
                tags = listOf("Mobility"),
                sortOrder = 1,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.FORM_RESPONSE,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = priya,
                createdAtMs = BASE_TS_MS - 5_400_000L,
                updatedAtMs = BASE_TS_MS - 2_200_000L,
                reactionTotal = 5u,
                myReactionEmoji = "🔥",
                room = FfiPostRoomRef("room-resp-rotterdam", FfiRoomKind.COMMENTS, 2u, BASE_TS_MS - 900_000L, true, true),
                can = can,
                document = null,
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
            FfiPostItem(
                id = "resp-2",
                spaceId = "space-climate-lab",
                spaceTitle = "Climate Lab",
                parentPostId = postId,
                stageId = "stage-2",
                stageName = "Stage 2 · Pilot Review",
                handle = "utrecht-cycle-sensors",
                url = null,
                title = "Utrecht Protected Cycle Lane Telemetry",
                tagline = "Open sensor kit measuring winter ridership and safety.",
                description = "Deploy 40 privacy-preserving pneumatic counters along regional commuter corridors with live open data exports.",
                tags = listOf("Cycling"),
                sortOrder = 2,
                status = FfiPostStatus.PUBLISHED,
                contentKind = FfiPostContentKind.FORM_RESPONSE,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = true,
                author = noah,
                createdAtMs = BASE_TS_MS - 8_400_000L,
                updatedAtMs = BASE_TS_MS - 4_200_000L,
                reactionTotal = 3u,
                myReactionEmoji = null,
                room = FfiPostRoomRef("room-resp-utrecht", FfiRoomKind.COMMENTS, 1u, BASE_TS_MS - 1_500_000L, true, true),
                can = can,
                document = null,
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            ),
        )
    }

    fun spaceMembers(spaceId: String): List<FfiSpaceMemberItem> = listOf(
        FfiSpaceMemberItem(
            id = "mem-1-$spaceId",
            actor = FfiSpaceActorSummary("actor-marcus", "Marcus Chen", "marcus", "USER", null, "MC", 1u),
            roles = listOf("Lead"),
            joinedAtMs = BASE_TS_MS - 864_000_000L,
        ),
        FfiSpaceMemberItem(
            id = "mem-2-$spaceId",
            actor = FfiSpaceActorSummary("actor-sofia", "Sofia Lind", "sofia", "USER", null, "SL", 4u),
            roles = listOf("Lead"),
            joinedAtMs = BASE_TS_MS - 764_000_000L,
        ),
        FfiSpaceMemberItem(
            id = "mem-3-$spaceId",
            actor = FfiSpaceActorSummary("actor-priya", "Priya Patel", "priya", "USER", null, "PP", 2u),
            roles = listOf("Contributor"),
            joinedAtMs = BASE_TS_MS - 464_000_000L,
        ),
    )

    fun discussionTimeline(roomId: String): List<FfiTimelineItem> = when (roomId) {
        "room-doc-discussion" -> listOf(
            FfiTimelineItem(
                id = "disc-doc-1",
                matrixEventId = "\$disc-doc-1",
                roomId = roomId,
                senderId = "actor-marcus",
                senderName = "Marcus Chen",
                senderAvatarMxc = null,
                senderAvatarMonogram = "MC",
                senderAvatarColorIndex = 1u,
                timestampMs = BASE_TS_MS - 3_200_000L,
                bodyPlain = "Can we confirm the off-peak depot tariff numbers before Friday's stakeholder review?",
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = listOf(FfiReactionGroup("👍", 2u, true, "\$react-doc-1")),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            ),
            FfiTimelineItem(
                id = "disc-doc-2",
                matrixEventId = "\$disc-doc-2",
                roomId = roomId,
                senderId = "actor-sofia",
                senderName = "Sofia Lind",
                senderAvatarMxc = null,
                senderAvatarMonogram = "SL",
                senderAvatarColorIndex = 4u,
                timestampMs = BASE_TS_MS - 1_600_000L,
                bodyPlain = "Updated the EUPL-1.2 telemetry schema table and linked the Q2 charter annex https://example.org/spaces/climate-lab/pdf/charter.pdf for partner sign-off.",
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = listOf(FfiReactionGroup("🔥", 1u, false, null)),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            ),
        )
        "room-resp-utrecht" -> listOf(
            FfiTimelineItem(
                id = "disc-utrecht-1",
                matrixEventId = "\$disc-utrecht-1",
                roomId = roomId,
                senderId = "actor-sofia",
                senderName = "Sofia Lind",
                senderAvatarMxc = null,
                senderAvatarMonogram = "SL",
                senderAvatarColorIndex = 4u,
                timestampMs = BASE_TS_MS - 2_700_000L,
                bodyPlain = "Utrecht's pneumatic sensor calibration matches our winter ridership baseline.",
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = listOf(FfiReactionGroup("👍", 2u, false, null)),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            ),
        )
        else -> listOf(
            FfiTimelineItem(
                id = "disc-m1",
                matrixEventId = "\$disc-m1",
                roomId = roomId,
                senderId = "actor-marcus",
                senderName = "Marcus Chen",
                senderAvatarMxc = null,
                senderAvatarMonogram = "MC",
                senderAvatarColorIndex = 1u,
                timestampMs = BASE_TS_MS - 3_600_000L,
                bodyPlain = "The Rotterdam depot numbers align cleanly with our Q2 co-financing envelope.",
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = listOf(FfiReactionGroup("👍", 3u, true, "\$react-1")),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            ),
            FfiTimelineItem(
                id = "disc-m2",
                matrixEventId = "\$disc-m2",
                roomId = roomId,
                senderId = "actor-priya",
                senderName = "Priya Patel",
                senderAvatarMxc = null,
                senderAvatarMonogram = "PP",
                senderAvatarColorIndex = 2u,
                timestampMs = BASE_TS_MS - 1_800_000L,
                bodyPlain = "> Estimated 34% peak-load reduction across 18 articulated routes.\n\nCan we validate grid-interconnect lead times and review https://example.org/spaces/climate-lab/pdf/charter.pdf before Thursday's vote?",
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = listOf(FfiReactionGroup("🔥", 2u, false, null)),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            ),
        )
    }

    fun wopiSession(
        documentId: String = "doc-office-budget",
        title: String = "Q2 Regional Impact Budget.xlsx",
        docType: DocumentKind = DocumentKind.OFFICE_SHEET,
        canEdit: Boolean = true,
    ): FfiWopiDocumentSession = FfiWopiDocumentSession(
        documentId = documentId,
        docType = docType,
        title = title,
        editorUrl = "https://office.example.org/browser/dist/cool.html?WOPISrc=https%3A%2F%2Fexample.org%2Fwopi%2Ffiles%2F$documentId",
        token = "demo-wopi-token",
        expiresAt = "2026-12-24T19:00:00Z",
        expiresAtMs = BASE_TS_MS + 3_600_000L,
        editDeniedReason = if (canEdit) null else "You have view-only access to this document.",
        canEdit = canEdit,
    )

    fun cachedPdfDocument(
        documentId: String = "doc-pdf-charter",
        title: String = "Climate Lab Charter 2026.pdf",
        localPath: String = "/tmp/demo-charter-2026.pdf",
    ): FfiCachedPdfDocument = FfiCachedPdfDocument(
        documentId = documentId,
        title = title,
        localPath = localPath,
        filename = title,
        sizeBytes = 428_512uL,
        url = "https://example.org/spaces/climate-lab/posts/charter-pdf",
        discussionRoomId = "room-doc-discussion",
    )

    /**
     * Rich multi-element demo Whiteboard encoded as genuine AKDL v1 & v2 display lists
     * showcasing frames, AKDL v2 hachure & zigzag TileFills, solid shapes, curved arrows,
     * dashed lines, cubic freedraw curves, multi-line text, embed placeholder, live cursors,
     * laser trail, and countdown timer.
     */
    fun sampleBoardState(
        documentId: String = "doc-board-system",
        title: String = "Clarity Mobile System Map",
        browserUrl: String? = "https://example.org/spaces/product-design/whiteboards/doc-board-system",
        editable: Boolean = false,
    ): ActiveBoardState {
        fun rectItem(
            id: String,
            x: Double,
            y: Double,
            w: Double,
            h: Double,
            ops: List<AkdlOp>,
            angle: Double = 0.0,
            layer: BoardLayer = BoardLayer.BASE,
            clip: BoardRect? = null,
        ) = BoardDrawItem(
            id = id,
            epoch = 1uL,
            x = x,
            y = y,
            width = w,
            height = h,
            angle = angle,
            bounds = BoardRect(x, y, w, h),
            opacity = 1.0,
            clip = clip,
            layer = layer,
            ops = AkdlEncoder.encode(ops),
        )

        val frame1 = BoardFrameInfo("frame-arch", "1. System Architecture", 40.0, 60.0, 520.0, 380.0)
        val frame2 = BoardFrameInfo("frame-ui", "2. Adaptive Breakpoints", 610.0, 60.0, 440.0, 380.0)

        fun roundedRectOps(w: Double, h: Double, r: Double = 14.0): List<AkdlOp> = listOf(
            AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
            AkdlOp.Move(r, 0.0),
            AkdlOp.Line(w - r, 0.0),
            AkdlOp.Quad(w, 0.0, w, r),
            AkdlOp.Line(w, h - r),
            AkdlOp.Quad(w, h, w - r, h),
            AkdlOp.Line(r, h),
            AkdlOp.Quad(0.0, h, 0.0, h - r),
            AkdlOp.Line(0.0, r),
            AkdlOp.Quad(0.0, 0.0, r, 0.0),
            AkdlOp.Close,
        )

        val tealInk = AkdlDecoder.rgbaToArgb(11, 114, 133, 255)
        val tealTile = AkdlDecoder.rgbaToArgb(11, 114, 133, 72)
        val amberInk = AkdlDecoder.rgbaToArgb(199, 119, 0, 255)
        val amberTile = AkdlDecoder.rgbaToArgb(245, 159, 0, 96)
        val indigoInk = AkdlDecoder.rgbaToArgb(95, 61, 196, 255)
        val indigoSoft = AkdlDecoder.rgbaToArgb(122, 77, 216, 40)
        val charcoal = AkdlDecoder.rgbaToArgb(26, 29, 33, 255)
        val mutedSlate = AkdlDecoder.rgbaToArgb(92, 102, 112, 255)
        val frameBorder = AkdlDecoder.rgbaToArgb(148, 163, 184, 180)
        val frameBg = AkdlDecoder.rgbaToArgb(255, 255, 255, 235)

        val items = listOf(
            // Frame 1 container
            rectItem(
                id = "el-frame-1",
                x = frame1.x,
                y = frame1.y,
                w = frame1.width,
                h = frame1.height,
                ops = roundedRectOps(frame1.width, frame1.height, 12.0) + listOf(
                    AkdlOp.Fill(frameBg),
                    AkdlOp.Stroke(frameBorder, 1.5, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                ),
            ),
            // Frame 2 container
            rectItem(
                id = "el-frame-2",
                x = frame2.x,
                y = frame2.y,
                w = frame2.width,
                h = frame2.height,
                ops = roundedRectOps(frame2.width, frame2.height, 12.0) + listOf(
                    AkdlOp.Fill(frameBg),
                    AkdlOp.Stroke(frameBorder, 1.5, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                ),
            ),
            // AKDL v2 hachure tile-filled rectangle: Rust Core
            rectItem(
                id = "el-rect-core",
                x = 76.0,
                y = 104.0,
                w = 210.0,
                h = 104.0,
                ops = roundedRectOps(210.0, 104.0, 12.0) + listOf(
                    AkdlOp.TileFill(
                        argb = tealTile,
                        size = 12.0,
                        angleRad = -Math.PI / 4.0,
                        width = 1.6,
                        edgeY = 6.0,
                        middleY = 6.5,
                        zigzag = false,
                    ),
                    AkdlOp.Stroke(tealInk, 2.2, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.TextLine(2, 16.0, charcoal, 105.0, 46.0, 186.0, AkdlDecoder.ALIGN_CENTER, "Rust Core Engine"),
                    AkdlOp.TextLine(3, 12.0, mutedSlate, 105.0, 68.0, 186.0, AkdlDecoder.ALIGN_CENTER, "AKDL v1/v2 · Yjs CRDT"),
                ),
            ),
            // AKDL v2 zigzag tile-filled diamond: Sync Gate
            rectItem(
                id = "el-diamond-sync",
                x = 342.0,
                y = 92.0,
                w = 180.0,
                h = 128.0,
                ops = listOf(
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(90.0, 0.0),
                    AkdlOp.Line(180.0, 64.0),
                    AkdlOp.Line(90.0, 128.0),
                    AkdlOp.Line(0.0, 64.0),
                    AkdlOp.Close,
                    AkdlOp.TileFill(
                        argb = amberTile,
                        size = 14.0,
                        angleRad = Math.PI / 6.0,
                        width = 1.6,
                        edgeY = 6.0,
                        middleY = 10.5,
                        zigzag = true,
                    ),
                    AkdlOp.Stroke(amberInk, 2.2, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.TextLine(2, 14.0, charcoal, 90.0, 60.0, 132.0, AkdlDecoder.ALIGN_CENTER, "Sync Gate"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 90.0, 78.0, 132.0, AkdlDecoder.ALIGN_CENTER, "mode=view"),
                ),
            ),
            // Solid-filled ellipse: Android Skia Canvas
            rectItem(
                id = "el-ellipse-skia",
                x = 160.0,
                y = 286.0,
                w = 240.0,
                h = 112.0,
                ops = listOf(
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(120.0, 0.0),
                    AkdlOp.Cubic(186.2, 0.0, 240.0, 25.0, 240.0, 56.0),
                    AkdlOp.Cubic(240.0, 87.0, 186.2, 112.0, 120.0, 112.0),
                    AkdlOp.Cubic(53.8, 112.0, 0.0, 87.0, 0.0, 56.0),
                    AkdlOp.Cubic(0.0, 25.0, 53.8, 0.0, 120.0, 0.0),
                    AkdlOp.Close,
                    AkdlOp.Fill(indigoSoft),
                    AkdlOp.Stroke(indigoInk, 2.2, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.TextLine(2, 15.0, charcoal, 120.0, 52.0, 192.0, AkdlDecoder.ALIGN_CENTER, "Android Canvas"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 120.0, 72.0, 192.0, AkdlDecoder.ALIGN_CENTER, "Clipped BitmapShader"),
                ),
            ),
            // Dashed connector Core -> Sync Gate
            rectItem(
                id = "el-line-dashed",
                x = 286.0,
                y = 152.0,
                w = 56.0,
                h = 10.0,
                ops = listOf(
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(0.0, 4.0),
                    AkdlOp.Line(54.0, 4.0),
                    AkdlOp.Stroke(mutedSlate, 2.0, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(6.0, 5.0), 0.0),
                ),
            ),
            // Curved arrow Sync Gate -> Android Canvas
            rectItem(
                id = "el-arrow-flow",
                x = 395.0,
                y = 220.0,
                w = 60.0,
                h = 122.0,
                ops = listOf(
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(36.0, 0.0),
                    AkdlOp.Quad(44.0, 88.0, 6.0, 112.0),
                    AkdlOp.Stroke(tealInk, 2.2, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(18.0, 102.0),
                    AkdlOp.Line(6.0, 112.0),
                    AkdlOp.Line(18.0, 120.0),
                    AkdlOp.Stroke(tealInk, 2.2, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                ),
            ),
            // Freedraw callout curve
            rectItem(
                id = "el-freedraw",
                x = 78.0,
                y = 226.0,
                w = 88.0,
                h = 74.0,
                ops = listOf(
                    AkdlOp.PathBegin(AkdlDecoder.FILL_NONZERO),
                    AkdlOp.Move(10.0, 4.0),
                    AkdlOp.Cubic(12.0, 42.0, 38.0, 58.0, 78.0, 64.0),
                    AkdlOp.Stroke(tealInk, 2.6, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                ),
            ),
            // Frame 2: Tablet card with cross-hatch (two rotated TileFills!)
            rectItem(
                id = "el-bp-tablet",
                x = 644.0,
                y = 104.0,
                w = 220.0,
                h = 132.0,
                ops = roundedRectOps(220.0, 132.0, 10.0) + listOf(
                    AkdlOp.TileFill(tealTile, 14.0, Math.PI / 4.0, 1.3, 7.0, 7.0, false),
                    AkdlOp.TileFill(tealTile, 14.0, -Math.PI / 4.0, 1.3, 7.0, 7.0, false),
                    AkdlOp.Stroke(tealInk, 2.0, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.TextLine(2, 15.0, charcoal, 14.0, 44.0, 192.0, AkdlDecoder.ALIGN_LEFT, "Wide Tablet >= 840 dp"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 14.0, 68.0, 192.0, AkdlDecoder.ALIGN_LEFT, "DocumentActivity window"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 14.0, 88.0, 192.0, AkdlDecoder.ALIGN_LEFT, "Ctrl+/-/0 · Shift+1 · PgDn"),
                ),
            ),
            // Frame 2: Phone card
            rectItem(
                id = "el-bp-phone",
                x = 890.0,
                y = 104.0,
                w = 128.0,
                h = 132.0,
                ops = roundedRectOps(128.0, 132.0, 10.0) + listOf(
                    AkdlOp.Fill(AkdlDecoder.rgbaToArgb(241, 243, 246, 255)),
                    AkdlOp.Stroke(charcoal, 1.8, AkdlDecoder.CAP_ROUND, AkdlDecoder.JOIN_ROUND, doubleArrayOf(), 0.0),
                    AkdlOp.TextLine(2, 14.0, charcoal, 64.0, 46.0, 108.0, AkdlDecoder.ALIGN_CENTER, "Phone"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 64.0, 68.0, 108.0, AkdlDecoder.ALIGN_CENTER, "Pinch & pan"),
                    AkdlOp.TextLine(2, 12.0, mutedSlate, 64.0, 86.0, 108.0, AkdlDecoder.ALIGN_CENTER, "View only"),
                ),
            ),
            // Frame 2: Embed placeholder card
            rectItem(
                id = "el-embed-proto",
                x = 644.0,
                y = 264.0,
                w = 374.0,
                h = 134.0,
                ops = listOf(
                    AkdlOp.Placeholder(
                        kind = AkdlDecoder.PLACEHOLDER_EMBED,
                        rect = AkdlRect(0.0, 0.0, 374.0, 134.0),
                        label = "Interactive Figma Spec · Open in Browser",
                    ),
                ),
            ),
        )

        val editSelectionBox = if (editable) {
            val sx = 76.0
            val sy = 104.0
            val sw = 210.0
            val sh = 104.0
            BoardSelectionBox(
                bounds = BoardRect(sx, sy, sw, sh),
                angle = 0.0,
                handles = listOf(
                    BoardHandle(BoardHandleKind.NORTH_WEST, BoardPoint(sx, sy)),
                    BoardHandle(BoardHandleKind.NORTH, BoardPoint(sx + sw * 0.5, sy)),
                    BoardHandle(BoardHandleKind.NORTH_EAST, BoardPoint(sx + sw, sy)),
                    BoardHandle(BoardHandleKind.EAST, BoardPoint(sx + sw, sy + sh * 0.5)),
                    BoardHandle(BoardHandleKind.SOUTH_EAST, BoardPoint(sx + sw, sy + sh)),
                    BoardHandle(BoardHandleKind.SOUTH, BoardPoint(sx + sw * 0.5, sy + sh)),
                    BoardHandle(BoardHandleKind.SOUTH_WEST, BoardPoint(sx, sy + sh)),
                    BoardHandle(BoardHandleKind.WEST, BoardPoint(sx, sy + sh * 0.5)),
                    BoardHandle(BoardHandleKind.ROTATE, BoardPoint(sx + sw * 0.5, sy - 24.0)),
                ),
            )
        } else {
            null
        }
        val editSnapGuides = if (editable) {
            listOf(
                BoardSnapGuide(BoardPoint(76.0, 60.0), BoardPoint(76.0, 440.0)),
                BoardSnapGuide(BoardPoint(40.0, 156.0), BoardPoint(560.0, 156.0)),
            )
        } else {
            emptyList()
        }

        val overlay = BoardOverlay(
            cursors = listOf(
                BoardCursor(
                    clientId = 101uL,
                    displayName = "Sofia Lind",
                    color = "#0B7285",
                    x = 304.0,
                    y = 228.0,
                    button = BoardPointerButton.UP,
                    tool = BoardPointerTool.POINTER,
                    viewportBounds = BoardRect(frame1.x, frame1.y, frame1.width, frame1.height),
                    isFollowed = false,
                    selectedElementIds = listOf("el-rect-core"),
                ),
                BoardCursor(
                    clientId = 202uL,
                    displayName = "Marcus Chen",
                    color = "#C77700",
                    x = 768.0,
                    y = 248.0,
                    button = BoardPointerButton.UP,
                    tool = BoardPointerTool.POINTER,
                    viewportBounds = BoardRect(frame2.x, frame2.y, frame2.width, frame2.height),
                    isFollowed = false,
                    selectedElementIds = emptyList(),
                ),
            ),
            laserTrails = listOf(
                BoardLaserTrail(
                    clientId = 101uL,
                    color = "#E53935",
                    points = listOf(
                        BoardPoint(88.0, 196.0),
                        BoardPoint(132.0, 186.0),
                        BoardPoint(188.0, 194.0),
                        BoardPoint(258.0, 182.0),
                    ),
                ),
            ),
            timer = BoardTimer(startedBy = "Sofia Lind", remainingSeconds = 165u),
            frameLabels = listOf(frame1, frame2),
            presenter = 101uL,
            selectionBox = editSelectionBox,
            marquee = null,
            snapGuides = editSnapGuides,
            bindingHalo = null,
            eraserTrail = emptyList(),
            gridSpacing = if (editable) 24.0 else null,
        )

        val demoUi = if (editable) {
            BoardUiState(
                tool = BoardTool.SELECT,
                toolLocked = false,
                selectionCount = 2uL,
                locked = false,
                grouped = false,
                style = BoardStyleSummary(
                    values = BoardStylePatch(
                        strokeColor = "#0B7285",
                        backgroundColor = null,
                        strokeWidth = 2.0,
                        strokeStyle = BoardStrokeStyle.SOLID,
                        fillStyle = BoardFillStyle.HACHURE,
                        roughness = 1.0,
                        rounded = true,
                        opacity = 100.0,
                        fontFamily = 2u,
                        fontSize = 16.0,
                        textAlign = BoardTextAlign.CENTER,
                        startArrowhead = null,
                        endArrowhead = null,
                        arrowType = null,
                    ),
                    mixed = listOf(BoardStyleField.BACKGROUND_COLOR),
                ),
                canUndo = true,
                canRedo = false,
                gridEnabled = true,
                snapEnabled = true,
                cursorKind = BoardCursorKind.DEFAULT,
            )
        } else {
            null
        }

        val sceneBounds = BoardRect(20.0, 30.0, 1050.0, 430.0)
        val demoMinimap = if (editable) {
            uniffi.alkemio_ffi.BoardMinimap(
                sceneBounds = sceneBounds,
                viewport = BoardRect(10.0, 20.0, 1080.0, 460.0),
                items = listOf(
                    uniffi.alkemio_ffi.BoardMinimapItem("el-frame-1", BoardRect(frame1.x, frame1.y, frame1.width, frame1.height), "#FFFFFF", "#475569", isFrame = true, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-frame-2", BoardRect(frame2.x, frame2.y, frame2.width, frame2.height), "#FFFFFF", "#475569", isFrame = true, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-rect-core", BoardRect(76.0, 104.0, 210.0, 104.0), "#0B728533", "#0B7285", isFrame = false, isSelected = true),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-diamond-sync", BoardRect(342.0, 92.0, 180.0, 128.0), "#F59F0033", "#C77700", isFrame = false, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-ellipse-skia", BoardRect(160.0, 286.0, 240.0, 112.0), "#7A4DD833", "#5F3DC4", isFrame = false, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-bp-tablet", BoardRect(644.0, 104.0, 220.0, 132.0), "#0B728522", "#0B7285", isFrame = false, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-bp-phone", BoardRect(890.0, 104.0, 128.0, 132.0), "#F1F3F6", "#1A1D21", isFrame = false, isSelected = false),
                    uniffi.alkemio_ffi.BoardMinimapItem("el-embed-proto", BoardRect(644.0, 264.0, 374.0, 134.0), "#F1F3F6", "#94A3B8", isFrame = false, isSelected = false),
                ),
            )
        } else {
            null
        }
        val demoFindHits = if (editable) {
            listOf(
                uniffi.alkemio_ffi.BoardSearchHit(
                    elementId = "el-diamond-sync",
                    snippet = "Sync Gate",
                    bounds = BoardRect(342.0, 92.0, 180.0, 128.0),
                    isFrame = false,
                ),
                uniffi.alkemio_ffi.BoardSearchHit(
                    elementId = "el-rect-core",
                    snippet = "Rust Core Engine",
                    bounds = BoardRect(76.0, 104.0, 210.0, 104.0),
                    isFrame = false,
                ),
            )
        } else {
            emptyList()
        }

        return ActiveBoardState(
            documentId = documentId,
            sessionId = "demo-board-session",
            title = title,
            contextLine = "Whiteboard · Product Design",
            browserUrl = browserUrl,
            intent = if (editable) DocumentIntent.EDIT else DocumentIntent.VIEW,
            status = CollabStatus(
                phase = CollabPhase.LIVE,
                save = CollabSaveState.SAVED,
                banner = null,
                editable = editable,
                viewOnly = !editable,
                hasUnsavedEdits = false,
                users = 3u,
            ),
            isLoading = false,
            rev = 1uL,
            backgroundColor = "#F8F9FA",
            itemsById = items.associateBy { it.id },
            order = items.map { it.id },
            sceneBounds = sceneBounds,
            frames = listOf(frame1, frame2),
            overlay = overlay,
            ui = demoUi,
            minimapVisible = editable,
            minimap = demoMinimap,
            findVisible = editable,
            findQuery = if (editable) "Sync" else "",
            findHits = demoFindHits,
            findActiveIndex = if (editable) 0 else -1,
            reactions = listOf(
                BoardFloatingReaction(
                    id = 1L,
                    emoji = "🚀",
                    x = 112.0,
                    y = 358.0,
                    senderName = "Sofia Lind",
                    color = "#0B7285",
                    createdAtMs = System.currentTimeMillis(),
                    durationMs = 60_000L,
                ),
            ),
        )
    }
}
