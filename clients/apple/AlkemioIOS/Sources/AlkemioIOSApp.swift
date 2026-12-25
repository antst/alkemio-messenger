import AlkemioAppleKit
import AlkemioFFI
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if os(iOS)
@MainActor
final class AlkemioIOSAppDelegate: NSObject, UIApplicationDelegate {
    static var sharedStore: MessengerStore?
    static var isSceneActive: Bool = true
    static var activeVisibleRoomId: String?
    static var isVisualQALaunch: Bool = false
    #if DEBUG
    static var visualQARequiresLandscape: Bool = false

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if Self.isVisualQALaunch && Self.visualQARequiresLandscape {
            return .landscape
        }
        return .all
    }
    #endif

    static func isRoomActivelyFocused(_ roomId: String) -> Bool {
        isSceneActive && activeVisibleRoomId == roomId
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        IOSNotificationCoordinator.shared.configure(
            onOpenRoom: { roomId in
                Task { @MainActor in
                    Self.sharedStore?.selectRoom(roomId)
                }
            },
            isRoomActivelyFocused: { roomId in
                Self.isRoomActivelyFocused(roomId)
            }
        )
        IOSCallKitCoordinator.shared.configure(
            onAnswer: { _, isVideo in
                Task { @MainActor in
                    await Self.sharedStore?.acceptIncomingCall(asVideo: isVideo)
                }
            },
            onEnd: { _ in
                Task { @MainActor in
                    if Self.sharedStore?.incomingCall != nil {
                        await Self.sharedStore?.declineIncomingCall()
                    } else {
                        await Self.sharedStore?.leaveActiveCall()
                    }
                }
            },
            onMuteChanged: { _, muted in
                Task { @MainActor in
                    if let store = Self.sharedStore, store.isCallMicEnabled == muted {
                        await store.toggleCallMic()
                    }
                }
            }
        )
        if !Self.isVisualQALaunch {
            Task { @MainActor in
                await Self.sharedStore?.bootstrap()
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        IOSNotificationCoordinator.shared.didRegisterAPNsToken(deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        IOSNotificationCoordinator.shared.didFailAPNsRegistration(error)
    }
}

@main
struct AlkemioIOSApp: App {
    @UIApplicationDelegateAdaptor(AlkemioIOSAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: MessengerStore
    private let visualQAScene: String?
    private let visualQAAppearanceOverride: ColorScheme?
    private let visualQALongPressItemId: String?

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let scene = Self.argumentValue(flag: "--visual-qa-scene", in: args)
        let appearanceArg = Self.argumentValue(flag: "--visual-qa-appearance", in: args)
        self.visualQAScene = scene
        if appearanceArg == "dark" {
            self.visualQAAppearanceOverride = .dark
        } else if appearanceArg == "light" {
            self.visualQAAppearanceOverride = .light
        } else {
            self.visualQAAppearanceOverride = nil
        }

        if let scene {
            AlkemioIOSAppDelegate.isVisualQALaunch = true
            AlkemioIOSAppDelegate.visualQARequiresLandscape = (scene == "ipad-expanded")
            let (qaStore, longPressId) = Self.makeVisualQAStore(scene: scene)
            self.visualQALongPressItemId = longPressId
            AlkemioIOSAppDelegate.sharedStore = qaStore
            _store = State(initialValue: qaStore)
            return
        }
        #else
        self.visualQAScene = nil
        self.visualQAAppearanceOverride = nil
        #endif

        AlkemioIOSAppDelegate.isVisualQALaunch = false
        self.visualQALongPressItemId = nil
        let initialStore = MessengerStore(
            dataDir: Self.defaultDataDirectory(),
            secureStore: KeychainSecureStore(),
            oauthAuthorizer: SystemBrowserOAuthAuthorizer()
        )
        initialStore.isRoomActivelyFocused = { roomId in
            AlkemioIOSAppDelegate.isRoomActivelyFocused(roomId)
        }
        initialStore.onUnreadBadgeChanged = { [weak initialStore] _ in
            let count = Int(initialStore?.effectiveBadgeCount ?? 0)
            IOSNotificationCoordinator.shared.updateAppIconBadge(count: count)
        }
        initialStore.onIncomingUnreadNotification = { payload in
            IOSNotificationCoordinator.shared.postLocalNotification(payload)
        }
        initialStore.onRoomMarkedRead = { roomId in
            IOSNotificationCoordinator.shared.clearNotifications(forRoomId: roomId)
        }
        initialStore.onClearAllNotifications = {
            IOSNotificationCoordinator.shared.clearAllNotifications()
        }
        AlkemioIOSAppDelegate.sharedStore = initialStore
        _store = State(initialValue: initialStore)
    }

    var body: some Scene {
        WindowGroup {
            AdaptiveMessengerShellView(
                store: store,
                initialLongPressItemId: visualQALongPressItemId,
                fixedCallElapsedSeconds: visualQAScene == "phone-call-stage" ? 265 : nil,
                onActiveRoomFocusChanged: { roomId in
                    AlkemioIOSAppDelegate.activeVisibleRoomId = roomId
                }
            )
            .tint(ClarityTokens.Colors.accent)
            .preferredColorScheme(visualQAAppearanceOverride ?? preferredColorScheme)
            .onOpenURL { url in
                _ = store.handlePushDeepLink(rawUrl: url.absoluteString)
            }
            .onChange(of: scenePhase, initial: true) { _, nextPhase in
                AlkemioIOSAppDelegate.isSceneActive = (nextPhase == .active)
            }
            .onChange(of: store.sessionState, initial: true) { _, nextState in
                if !AlkemioIOSAppDelegate.isVisualQALaunch, nextState == .signedIn {
                    IOSNotificationCoordinator.shared.requestAuthorizationAfterSignIn()
                }
            }
            #if DEBUG
            .onAppear {
                if visualQAScene == "ipad-expanded",
                   let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene
                {
                    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft)) { _ in }
                }
            }
            #endif
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch store.appPreferences.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    #if DEBUG
    private static func argumentValue(flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }
    #endif

    private static func defaultDataDirectory() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Alkemio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    #if DEBUG
    // MARK: - Synthetic Visual QA Fixture Builder (Zero Real User Data, DEBUG Only)

    private static func makeVisualQAStore(scene: String) -> (MessengerStore, String?) {
        let qaDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-ios-qa-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: qaDir, withIntermediateDirectories: true)
        let store = MessengerStore(
            dataDir: qaDir.path,
            secureStore: InMemoryQASecureStore(),
            oauthAuthorizer: NoopQAOAuthAuthorizer()
        )
        store.sessionState = .signedIn
        store.myProfile = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "User",
            kind: .user,
            handle: "elena",
            displayName: "Elena Vance",
            tagline: "Design Systems Lead",
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            avatarMonogram: "EV",
            avatarColorIndex: 0,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: "Elena",
            lastName: "Vance",
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: true)
        )
        store.badgeSummary = FfiBadgeSummary(unreadChats: 2, unreadMessages: 6, mentions: 1)
        store.chatFolders = [
            FfiChatFolderSummary(folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: false), chatCount: 6, unreadChatCount: 2, mutedUnreadChatCount: 1, mentionCount: 1),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "unread", kind: .unread, title: "Unread", iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: true), chatCount: 2, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 1),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "people", kind: .people, title: "People", iconEmoji: nil, position: 2, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "groups", kind: .groups, title: "Groups", iconEmoji: nil, position: 3, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 1, mentionCount: 1),
        ]

        let nowMs: Int64 = 1_766_200_000_000
        let rooms: [FfiRoomSummary] = [
            FfiRoomSummary(
                id: "room-design", matrixRoomId: "!design:alkem.io", kind: .group,
                title: "Product Design", topic: "Alkemio Clarity & mobile shell",
                avatarMxc: nil, avatarMonogram: "PD", avatarColorIndex: 0,
                unreadCount: 0, highlightCount: 0, lastMessageId: nil,
                lastMessagePreview: "Updated the 72 pt phone rows and adaptive iPad inspector.",
                lastMessageTsMs: nowMs - 60_000, typingActorIds: [], typingNames: [],
                isPinned: true, isMuted: false, isArchived: false, isMarkedUnread: false,
                draftText: nil, peerPresence: nil, fullyReadEventId: nil, fullyReadUpToTsMs: nil,
                peerReadEventId: nil, peerReadUpToTsMs: nil, directPeerId: nil,
                isVirtualContributor: false, canEditInfo: true, canInvite: true,
                canKickBan: true, canManageRoles: true, canResetConversation: false,
                activeCallId: nil, activeCallParticipants: [], activeCallMemberships: [],
                folderIds: []
            ),
            FfiRoomSummary(
                id: "room-sofia", matrixRoomId: "!sofia:alkem.io", kind: .direct,
                title: "Sofia Lind", topic: nil,
                avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4,
                unreadCount: 2, highlightCount: 0, lastMessageId: nil,
                lastMessagePreview: "Sent over the updated icon set",
                lastMessageTsMs: nowMs - 180_000, typingActorIds: ["actor-sofia"], typingNames: ["Sofia"],
                isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
                draftText: nil, peerPresence: .online, fullyReadEventId: nil, fullyReadUpToTsMs: nil,
                peerReadEventId: nil, peerReadUpToTsMs: nil, directPeerId: "actor-sofia",
                isVirtualContributor: false, canEditInfo: false, canInvite: false,
                canKickBan: false, canManageRoles: false, canResetConversation: false,
                activeCallId: nil, activeCallParticipants: [], activeCallMemberships: [],
                folderIds: []
            ),
            FfiRoomSummary(
                id: "room-release", matrixRoomId: "!release:alkem.io", kind: .group,
                title: "Release Sync", topic: "Weekly release",
                avatarMxc: nil, avatarMonogram: "RS", avatarColorIndex: 2,
                unreadCount: 4, highlightCount: 1, lastMessageId: nil,
                lastMessagePreview: "Started a video call",
                lastMessageTsMs: nowMs - 420_000, typingActorIds: [], typingNames: [],
                isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
                draftText: nil, peerPresence: nil, fullyReadEventId: nil, fullyReadUpToTsMs: nil,
                peerReadEventId: nil, peerReadUpToTsMs: nil, directPeerId: nil,
                isVirtualContributor: false, canEditInfo: true, canInvite: true,
                canKickBan: false, canManageRoles: false, canResetConversation: false,
                activeCallId: "call-sync", activeCallParticipants: ["actor-marcus", "actor-priya"], activeCallMemberships: [],
                folderIds: []
            ),
            FfiRoomSummary(
                id: "room-marcus", matrixRoomId: "!marcus:alkem.io", kind: .direct,
                title: "Marcus Chen", topic: nil,
                avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1,
                unreadCount: 0, highlightCount: 0, lastMessageId: nil,
                lastMessagePreview: "Sounds good, talk tomorrow",
                lastMessageTsMs: nowMs - 1_800_000, typingActorIds: [], typingNames: [],
                isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
                draftText: "Let's finalize the rollout checklist", peerPresence: .unavailable,
                fullyReadEventId: nil, fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
                directPeerId: "actor-marcus", isVirtualContributor: false,
                canEditInfo: false, canInvite: false, canKickBan: false, canManageRoles: false,
                canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
                activeCallMemberships: [], folderIds: []
            ),
            FfiRoomSummary(
                id: "room-ci", matrixRoomId: "!ci:alkem.io", kind: .group,
                title: "CI & Alerts", topic: nil,
                avatarMxc: nil, avatarMonogram: "CI", avatarColorIndex: 3,
                unreadCount: 12, highlightCount: 0, lastMessageId: nil,
                lastMessagePreview: "Build #412 passed on macOS & iOS",
                lastMessageTsMs: nowMs - 3_600_000, typingActorIds: [], typingNames: [],
                isPinned: false, isMuted: true, isArchived: false, isMarkedUnread: false,
                draftText: nil, peerPresence: nil, fullyReadEventId: nil, fullyReadUpToTsMs: nil,
                peerReadEventId: nil, peerReadUpToTsMs: nil, directPeerId: nil,
                isVirtualContributor: false, canEditInfo: false, canInvite: false,
                canKickBan: false, canManageRoles: false, canResetConversation: false,
                activeCallId: nil, activeCallParticipants: [], activeCallMemberships: [],
                folderIds: []
            ),
            FfiRoomSummary(
                id: "room-ai", matrixRoomId: "!ai:alkem.io", kind: .direct,
                title: "Alkemio Guidance", topic: nil,
                avatarMxc: nil, avatarMonogram: "AG", avatarColorIndex: 6,
                unreadCount: 0, highlightCount: 0, lastMessageId: nil,
                lastMessagePreview: "Here's a summary of the Clarity spacing tokens.",
                lastMessageTsMs: nowMs - 7_200_000, typingActorIds: [], typingNames: [],
                isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
                draftText: nil, peerPresence: nil, fullyReadEventId: nil, fullyReadUpToTsMs: nil,
                peerReadEventId: nil, peerReadUpToTsMs: nil, directPeerId: "actor-ai",
                isVirtualContributor: true, canEditInfo: false, canInvite: false,
                canKickBan: false, canManageRoles: false, canResetConversation: true,
                activeCallId: nil, activeCallParticipants: [], activeCallMemberships: [],
                folderIds: []
            ),
        ]
        store.rooms = rooms
        store.allNonArchivedRooms = rooms
        store.alkemioNotificationsUnreadCount = 3
        store.roomMembers = [
            FfiRoomMember(actorId: "actor-me", matrixUserId: "@elena:alkem.io", displayName: "Elena Vance", avatarMxc: nil, avatarMonogram: "EV", avatarColorIndex: 0, role: .admin, presence: .online),
            FfiRoomMember(actorId: "actor-marcus", matrixUserId: "@marcus:alkem.io", displayName: "Marcus Chen", avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1, role: .moderator, presence: .online),
            FfiRoomMember(actorId: "actor-priya", matrixUserId: "@priya:alkem.io", displayName: "Priya Patel", avatarMxc: nil, avatarMonogram: "PP", avatarColorIndex: 2, role: .member, presence: .unavailable),
            FfiRoomMember(actorId: "actor-sofia", matrixUserId: "@sofia:alkem.io", displayName: "Sofia Lind", avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4, role: .member, presence: .online),
        ]

        let reactions: [FfiReactionGroup] = [
            FfiReactionGroup(key: "👍", count: 4, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen"]),
            FfiReactionGroup(key: "🚀", count: 3, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Sofia Lind"]),
        ]
        store.timeline = [
            FfiTimelineItem(
                id: "qa-m0a", matrixEventId: "$qa-m0a", roomId: "room-design",
                senderId: "actor-marcus", senderName: "Marcus Chen",
                senderAvatarMxc: nil, senderAvatarMonogram: "MC", senderAvatarColorIndex: 1,
                timestampMs: nowMs - 900_000,
                bodyPlain: "Kicking off the iOS & iPadOS Clarity verification pass today.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Kicking off the iOS & iPadOS Clarity verification pass today.")])],
                mentionedUserIds: [], mentionsRoom: false,
                mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                isVoiceNote: false, isRedacted: false, isEdited: false,
                replyToId: nil, threadRootId: nil, threadReplyCount: 0,
                reactions: [], sendState: .sent, localEchoId: nil,
                serverTsObserved: true, isGroupedWithPrevious: false, startsNewDayUtc: true
            ),
            FfiTimelineItem(
                id: "qa-m0b", matrixEventId: "$qa-m0b", roomId: "room-design",
                senderId: "actor-sofia", senderName: "Sofia Lind",
                senderAvatarMxc: nil, senderAvatarMonogram: "SL", senderAvatarColorIndex: 4,
                timestampMs: nowMs - 720_000,
                bodyPlain: "Verified dark mode contrast on all badges and folder chips.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Verified dark mode contrast on all badges and folder chips.")])],
                mentionedUserIds: [], mentionsRoom: false,
                mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                isVoiceNote: false, isRedacted: false, isEdited: false,
                replyToId: nil, threadRootId: nil, threadReplyCount: 0,
                reactions: [], sendState: .sent, localEchoId: nil,
                serverTsObserved: true, isGroupedWithPrevious: false, startsNewDayUtc: false
            ),
            FfiTimelineItem(
                id: "qa-m1", matrixEventId: "$qa-m1", roomId: "room-design",
                senderId: "actor-priya", senderName: "Priya Patel",
                senderAvatarMxc: nil, senderAvatarMonogram: "PP", senderAvatarColorIndex: 2,
                timestampMs: nowMs - 480_000,
                bodyPlain: "Morning team! Tested the real iPhone safe-area tab bar and adaptive iPad 3-column inspector.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Morning team! Tested the real iPhone safe-area tab bar and adaptive iPad 3-column inspector.")])],
                mentionedUserIds: [], mentionsRoom: false,
                mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                isVoiceNote: false, isRedacted: false, isEdited: false,
                replyToId: nil, threadRootId: nil, threadReplyCount: 0,
                reactions: [], sendState: .sent, localEchoId: nil,
                serverTsObserved: true, isGroupedWithPrevious: false, startsNewDayUtc: false
            ),
            FfiTimelineItem(
                id: "qa-m2", matrixEventId: "$qa-m2", roomId: "room-design",
                senderId: "actor-marcus", senderName: "Marcus Chen",
                senderAvatarMxc: nil, senderAvatarMonogram: "MC", senderAvatarColorIndex: 1,
                timestampMs: nowMs - 120_000,
                bodyPlain: "Updated the 72 pt phone rows, 52 pt avatars, and full TimelineView parity on iPhone!",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Updated the 72 pt phone rows, 52 pt avatars, and full TimelineView parity on iPhone!")])],
                mentionedUserIds: [], mentionsRoom: false,
                mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                isVoiceNote: false, isRedacted: false, isEdited: false,
                replyToId: nil, threadRootId: nil, threadReplyCount: 2,
                reactions: reactions, sendState: .sent, localEchoId: nil,
                serverTsObserved: true, isGroupedWithPrevious: false, startsNewDayUtc: false
            ),
            FfiTimelineItem(
                id: "qa-m3", matrixEventId: "$qa-m3", roomId: "room-design",
                senderId: "actor-sofia", senderName: "Sofia Lind",
                senderAvatarMxc: nil, senderAvatarMonogram: "SL", senderAvatarColorIndex: 4,
                timestampMs: nowMs - 60_000,
                bodyPlain: "Swipe-left-to-reply and long-press reactions feel super crisp on iOS.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Swipe-left-to-reply and long-press reactions feel super crisp on iOS.")])],
                mentionedUserIds: [], mentionsRoom: false,
                mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                isVoiceNote: false, isRedacted: false, isEdited: false,
                replyToId: "qa-m2", threadRootId: nil, threadReplyCount: 0,
                reactions: [], sendState: .sent, localEchoId: nil,
                serverTsObserved: true, isGroupedWithPrevious: false, startsNewDayUtc: false
            ),
        ]

        switch scene {
        case "phone-chats":
            store.selectedRoomId = nil
            return (store, nil)
        case "phone-timeline-longpress":
            store.selectedRoomId = "room-design"
            return (store, "qa-m2")
        case "phone-composer-attachments":
            store.selectedRoomId = "room-design"
            store.composerText = "Uploading the updated Clarity icon pack for @Marcus"
            let sampleURL = qaDir.appendingPathComponent("clarity-icons.png")
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96))
            let img = renderer.image { ctx in
                UIColor(red: 0.09, green: 0.44, blue: 0.52, alpha: 1.0).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
            }
            if let png = img.pngData() {
                try? png.write(to: sampleURL)
                store.stageAttachments(urls: [sampleURL])
            }
            return (store, nil)
        case "phone-call-stage":
            store.selectedRoomId = "room-sofia"
            store.activeCall = ActiveCallSession(
                roomId: "room-sofia",
                roomTitle: "Sofia Lind",
                callId: "call-qa-1",
                joinToken: "tok-qa",
                isVideoInitial: true
            )
            store.callConnectionState = .connected
            store.isCallMicEnabled = true
            store.isCallCameraEnabled = true
            store.showCallStage = true
            store.callParticipants = [
                CallParticipantState(id: "actor-sofia", name: "Sofia Lind", isLocal: false, isSpeaking: true, isMuted: false, hasCamera: false, hasScreenShare: false),
                CallParticipantState(id: "actor-me", name: "You", isLocal: true, isSpeaking: false, isMuted: false, hasCamera: true, hasScreenShare: false),
            ]
            return (store, nil)
        case "ipad-expanded":
            store.selectedRoomId = "room-design"
            store.inspectorMode = .roomInfo
            return (store, nil)
        default:
            store.selectedRoomId = nil
            return (store, nil)
        }
    }
    #endif
}

#if DEBUG
private final class InMemoryQASecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "ios-visual-qa" }
}

private final class NoopQAOAuthAuthorizer: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        throw NSError(domain: "AlkemioIOSQA", code: 1)
    }
}
#endif
#endif
