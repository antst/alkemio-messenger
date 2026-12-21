package io.alkem.messenger.core

import io.alkem.messenger.platform.CallAudioRoute
import io.alkem.messenger.platform.CallParticipantSnapshot
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.CollabStatus
import uniffi.alkemio_ffi.Collaborator
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiActorCapabilities
import uniffi.alkemio_ffi.FfiActorKind
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiAppBadgeMode
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiAppearancePreference
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiCallConnectionState
import uniffi.alkemio_ffi.FfiCallLayoutMode
import uniffi.alkemio_ffi.FfiChatFolder
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiMediaKind
import uniffi.alkemio_ffi.FfiMemberRole
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiNotificationScope
import uniffi.alkemio_ffi.FfiNotificationSound
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiProfileVisibility
import uniffi.alkemio_ffi.FfiReactionGroup
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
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
            id = "notif-1",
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
        ),
        FfiAlkemioNotificationItem(
            id = "notif-2",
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
        ),
        FfiAlkemioNotificationItem(
            id = "notif-3",
            category = "post",
            kind = "comment",
            title = "Alkemio Release Notes",
            body = "Priya Patel commented on Native Android v0.0.1 roadmap: \"Adaptive master-detail Activity triage feels super crisp on both Pixel phones and wide tablets.\"",
            actorName = "Priya Patel",
            actorAvatarMxc = null,
            actorAvatarMonogram = "PP",
            actorAvatarColorIndex = 2u,
            isRead = true,
            createdAtMs = BASE_TS_MS - 10_800_000L,
            browserUrl = "https://example.org/posts/android-roadmap",
            documentTarget = null,
        ),
        FfiAlkemioNotificationItem(
            id = "notif-4",
            category = "space",
            kind = "invitation",
            title = "Invitation · Open Energy Transition",
            body = "Noah Becker invited you to collaborate as a contributor in Open Energy Transition.",
            actorName = "Noah Becker",
            actorAvatarMxc = null,
            actorAvatarMonogram = "NB",
            actorAvatarColorIndex = 5u,
            isRead = false,
            createdAtMs = BASE_TS_MS - 18_000_000L,
            browserUrl = "https://example.org/spaces/open-energy",
            documentTarget = null,
        ),
    )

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
        val p1 = "Align municipal climate benchmarks and native Clarity accessibility checks before Friday's stakeholder review."
        val p2 = "Key deliverables"
        val p3 = "Verify contrast ratios across Light, Dark, and High Contrast tokens"
        val p4 = "Confirm live Memo collaboration with zero WebView overhead"
        val p5 = "Rollout sequence"
        val p6 = "Validate adaptive reading measure on phone and tablet"
        val p7 = "Verify hardware Ctrl chords and IME composition sync"
        val p8 = "Confirm Light and Dark Visual QA screenshots"
        val p9 = "Notes & commands"
        val p10 = "Shared decisions stay grounded in real community workflows."
        val p11 = "./gradlew testDebugUnitTest --warning-mode all"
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
                    run("Align municipal climate benchmarks and "),
                    run("native Clarity accessibility checks", listOf(MemoMark(MemoMarkKind.BOLD, null))),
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
            listOf("Accessibility audit", "Marcus Chen", "Ready"),
            listOf("Native Memo editor", "Anton", "In review"),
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
        val nativeOffset = flowText.indexOf("native").coerceAtLeast(0).toUInt()
        val caretPt = MemoPoint(segment = 0u, cell = null, offset = nativeOffset)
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
            "phone-activity", "phone-activity-detail-space" -> MobileRootTab.Activity
            "phone-settings" -> MobileRootTab.Settings
            else -> MobileRootTab.Chats
        }
        val showTabletActivity = scene == "tablet-activity-empty" || scene == "tablet-activity-detail-memo"
        val selectedNotifId = when (scene) {
            "tablet-activity-detail-memo" -> "notif-1"
            "phone-activity-detail-space" -> "notif-3"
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
            "call-stage-share" -> ActiveCallState(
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
        val notifications = notifications()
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
            openMemos = if (scene == "phone-memo" || scene == "tablet-memo") {
                mapOf("doc-memo-policy" to sampleMemoState())
            } else {
                emptyMap()
            },
            activePhoneMemoId = if (scene == "phone-memo" || scene == "tablet-memo") "doc-memo-policy" else null,
            appPreferences = prefs,
            activeCompactTab = selectedTab,
            showTabletActivityFeed = showTabletActivity,
            inspectorMode = inspectorMode,
            activeCall = activeCall,
            incomingCall = incomingCall,
            isDemoMode = true,
        )
    }
}
